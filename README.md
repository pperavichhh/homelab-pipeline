# homelab-pipeline

A small data pipeline that answers one question about my home server:

> **How much memory and CPU do my Docker containers reserve compared with what they actually use?**

Every 5 minutes a Python script reads each container's usage straight from Linux cgroups,
stores it in PostgreSQL, and SQL + Grafana turn it into answers.

```
cgroup v2 files ──► collect.py ──► PostgreSQL ──► queries.sql   (terminal)
 (/sys/fs/cgroup)   (cron, 5 min)   (hl-db)    └─► Grafana       (dashboard)
```

![Dashboard](docs/dashboard.png)
<sub>Screenshot from a test run with 2 days of generated data.</sub>

## Hardware

A fanless mini PC (Intel Celeron N5105, 4 cores, 8 GB RAM) running Ubuntu Server with Docker.
It already hosts a file server and other services, so this project had to be **light** and
**not disturb anything already running**.

## Results

_Coming after 7 days of data collection._ <!-- fill in: limit vs peak per container, what I changed -->

First manual reading: the file-server container had a **768 MiB** limit, used **45 MiB** right now
and **172 MiB** at its peak — the limit was about 4.5× its highest use ever.

## Design decisions

| Decision | Why |
|---|---|
| Plain Ubuntu + Docker, not Proxmox | The guide I started from installs Proxmox, which wipes the disk. This machine already holds real data and had no backup yet. Same learning goals, no reinstall. |
| Read `/sys/fs/cgroup` directly | No access to `docker.sock` needed (that socket is effectively root). The kernel's own numbers are what the limits are enforced against. |
| Store raw `cpu.stat usage_usec`, not "% CPU" | It is a counter that only grows. Storing it raw keeps the data honest; SQL `LAG()` turns two rows into cores used. Negative differences (container restarted) are filtered out. |
| 5-minute buckets + `PRIMARY KEY (ts, name)` + `ON CONFLICT DO NOTHING` | Running the collector twice in the same window cannot create duplicates, so re-runs and retries are safe. |
| `memory.max` vs `memory.peak` | `max` is the ceiling I set (or `max` = no limit). `peak` is the highest it has really reached. Over-reservation = ceiling ÷ real use. |
| Everything bound to `127.0.0.1` | Docker's port publishing bypasses the `ufw` firewall. Grafana is reached only through `tailscale serve` (private network), never exposed to the internet. |
| Read-only `grafana_ro` database role | The dashboard can read the data but cannot change or delete it. |
| `mem_limit` on every container | The monitoring stack must not starve the services it watches (DB ~70 MB, Grafana ~140 MB in practice). |

## Files

| File | What it does |
|---|---|
| `compose.yml` | PostgreSQL 17 (`hl-db`) on `127.0.0.1:5433` |
| `schema.sql` | The `usage` table |
| `collect.py` | Reads cgroups for every running container, inserts one row each |
| `queries.sql` | 6 queries: latest, data health, over-reservation, CPU cores, busiest hour, gaps |
| `dash.sql` | One-screen terminal dashboard |
| `grafana.yml` + `grafana-setup.sh` | Grafana with data source and dashboard set up in one command |
| `NOTES.md` | What I learned along the way |

## Run it

Needs Linux with cgroup v2 (Ubuntu 22.04+), Docker, and `python3-psycopg`.

```bash
git clone https://github.com/pperavichhh/homelab-pipeline && cd homelab-pipeline
sudo apt install -y python3-psycopg

# 1. database (password goes into .env, which git ignores)
echo "POSTGRES_PASSWORD=$(openssl rand -hex 16)" > .env && chmod 600 .env
docker compose up -d
docker exec -i hl-db psql -U pipeline -d homelab < schema.sql

# 2. collect once by hand, then every 5 minutes with cron
sudo python3 collect.py          # root (or CAP_DAC_READ_SEARCH) to read every cgroup
( sudo crontab -l 2>/dev/null; echo "*/5 * * * * cd $PWD && python3 collect.py >> collect.log 2>&1" ) | sudo crontab -

# 3. look at the data
docker exec -i hl-db psql -U pipeline -d homelab < queries.sql
watch -n 60 "docker exec -i hl-db psql -U pipeline -d homelab < dash.sql"

# 4. Grafana dashboard (optional)
bash grafana-setup.sh
```

Grafana login is `admin` with the `GRAFANA_ADMIN_PASSWORD` that the script writes to `.env`.

## Next

- [ ] 7 days of data → right-size the limits and write up the results
- [ ] Grafana alert when a container passes 80% of its limit
- [ ] Response-time check for the web services
- [ ] Move the SQL transformations into dbt
