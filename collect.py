import glob, os, subprocess, time
from datetime import datetime, timezone
import psycopg

HERE = os.path.dirname(os.path.abspath(__file__))   # folder this script lives in


def read_text(path):
    # Return the file's content, or None if the file does not exist.
    try:
        return open(path).read().strip()
    except FileNotFoundError:
        return None


def read_number(path):
    # cgroup files hold a number, or the word "max" meaning "no limit".
    raw = read_text(path)
    if raw is None or raw == "max":
        return None
    return int(raw)


def read_cpu_usec(folder):
    # First line of cpu.stat looks like: "usage_usec 1320146808"
    first = read_text(folder + "/cpu.stat").splitlines()[0]
    return int(first.split()[1])


def container_names():
    # Map full container ID -> name, from `docker ps`.
    out = subprocess.run(["docker", "ps", "--no-trunc", "--format", "{{.ID}} {{.Names}}"],
                         capture_output=True, text=True, check=True).stdout
    return dict(line.split() for line in out.splitlines())


def password():
    # Read the DB password from .env so it is never written in the code.
    for line in open(HERE + "/.env"):
        if line.startswith("POSTGRES_PASSWORD="):
            return line.strip().split("=", 1)[1]


# Round the current time down to its 5-minute bucket, e.g. 14:07 -> 14:05.
# Every run inside the same bucket gets the same ts, so the primary key
# stops duplicate rows.
now = int(time.time())
ts = datetime.fromtimestamp(now - now % 300, timezone.utc)

# One row per running container.
names = container_names()
rows = []
for cid, name in names.items():
    folder = f"/sys/fs/cgroup/system.slice/docker-{cid}.scope"
    rows.append((ts, name,
                 read_number(folder + "/memory.current"),
                 read_number(folder + "/memory.peak"),
                 read_number(folder + "/memory.max"),
                 read_cpu_usec(folder)))

# Insert all rows in one transaction; "with" commits at the end, or rolls back on error.
with psycopg.connect(host="127.0.0.1", port=5433, dbname="homelab",
                     user="pipeline", password=password()) as conn:
    inserted = 0
    for row in rows:
        cur = conn.execute(
            # ON CONFLICT DO NOTHING: skip a row that already exists for this bucket.
            "INSERT INTO usage VALUES (%s, %s, %s, %s, %s, %s) ON CONFLICT DO NOTHING", row)
        inserted += cur.rowcount   # 1 if inserted, 0 if skipped

print(f"OK {ts:%H:%M} inserted {inserted}/{len(rows)} rows")
