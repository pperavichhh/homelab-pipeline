# Notes — things I learned

## cgroup v2
- Each Docker container has a folder: `/sys/fs/cgroup/system.slice/docker-<full id>.scope/`.
- `memory.current` = bytes in use now. Divide by 1024² for MiB.
- `memory.max` = the **ceiling** (limit), not the highest value reached. `max` means no limit.
  The highest value reached is `memory.peak`.
- `cpu.stat` → `usage_usec` = total CPU time used since the container started, in microseconds.
  It only grows. CPU in cores = Δusage_usec ÷ Δwall-clock µs. 0.007 cores ≈ 0.7% of one core.
- A tiny CPU number printed as `0.0000` is rounding, not a bug.

## Python
- `open(path)` in an example means "put your own variable here" — `path` must exist first.
- `.splitlines()[0].split()[1]` = first line, second word.

## SQL
- `DISTINCT ON (name) ... ORDER BY name, ts DESC` = newest row per container.
- `LAG(x) OVER (PARTITION BY name ORDER BY ts)` = previous row's value for the same container.
- `generate_series` + `LEFT JOIN ... WHERE IS NULL` finds missing time buckets.
- `NULLIF(x, 0)` avoids division by zero.

## Docker / network
- Docker port publishing bypasses `ufw`. Bind to `127.0.0.1` unless something must be public.
- `tailscale serve` = only my devices. `tailscale funnel` = the whole internet. Dashboards use serve.
- Grafana's first page load can be blank — refresh.

## cron
- `crontab -e` takes effect on the next minute (log shows `RELOAD`).
- cron runs commands with /bin/sh, so `~` works, but full paths are clearer.
- syslog shows UTC (+00:00), journalctl shows local time (+07:00). Same moment.
- A manual run prints to the terminal; only the cron run writes to collect.log.
