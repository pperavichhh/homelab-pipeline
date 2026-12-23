#!/usr/bin/env bash
# One-shot Grafana setup: starts Grafana, creates a read-only DB role,
# connects the data source and installs the "Homelab" dashboard.
# Safe to re-run: it updates what is already there.
#   bash grafana-setup.sh      (from the repo folder)
set -euo pipefail
cd "$(dirname "$0")"
[ -f .env ] && [ -f compose.yml ] || { echo "run this from the repo folder (needs .env and compose.yml)"; exit 1; }

# 1. Passwords: add to .env only if missing (never printed).
grep -q '^GRAFANA_DB_PASSWORD=' .env    || echo "GRAFANA_DB_PASSWORD=$(openssl rand -hex 16)" >> .env
grep -q '^GRAFANA_ADMIN_PASSWORD=' .env || echo "GRAFANA_ADMIN_PASSWORD=$(openssl rand -hex 8)" >> .env
chmod 600 .env
set -a; . ./.env; set +a

# 2. Grafana service in its own file, so compose.yml is left untouched.
if [ ! -f grafana.yml ]; then
cat > grafana.yml <<'YAML'
services:
  grafana:
    image: grafana/grafana-oss:12.4.3
    container_name: hl-grafana
    restart: unless-stopped
    environment:
      GF_SECURITY_ADMIN_PASSWORD: ${GRAFANA_ADMIN_PASSWORD}
      GF_USERS_ALLOW_SIGN_UP: "false"
      GF_ANALYTICS_REPORTING_ENABLED: "false"
    ports:
      - "127.0.0.1:3001:3000"     # local only; reach it through tailscale serve
    volumes:
      - hl-grafana:/var/lib/grafana
    mem_limit: 512m

volumes:
  hl-grafana:
YAML
fi
echo "==> starting Grafana"
docker compose -f compose.yml -f grafana.yml up -d grafana

# 3. Read-only role for Grafana (it can SELECT, never change data).
echo "==> read-only database role"
docker exec -i hl-db psql -q -v ON_ERROR_STOP=1 -U pipeline -d homelab <<SQL
DO \$\$ BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'grafana_ro') THEN CREATE ROLE grafana_ro LOGIN; END IF;
END \$\$;
ALTER ROLE grafana_ro LOGIN PASSWORD '${GRAFANA_DB_PASSWORD}';
GRANT USAGE ON SCHEMA public TO grafana_ro;
GRANT SELECT ON ALL TABLES IN SCHEMA public TO grafana_ro;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT ON TABLES TO grafana_ro;
SQL

# 4. Wait for Grafana, then push the data source and dashboard through its API.
echo "==> waiting for Grafana"
for _ in $(seq 1 60); do curl -fs -o /dev/null http://127.0.0.1:3001/api/health && break; sleep 2; done

python3 - <<'PY'
import base64, json, os, urllib.error, urllib.request

API = "http://127.0.0.1:3001"
AUTH = "Basic " + base64.b64encode(f"admin:{os.environ['GRAFANA_ADMIN_PASSWORD']}".encode()).decode()
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))   # talk to localhost directly


def call(method, path, body=None):
    req = urllib.request.Request(API + path, method=method,
                                 data=json.dumps(body).encode() if body is not None else None,
                                 headers={"Authorization": AUTH, "Content-Type": "application/json"})
    try:
        with opener.open(req, timeout=20) as r:
            return r.status, json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read() or b"{}")


# --- data source (uid "hl"): create, or update if it exists -------------------
ds = {
    "uid": "hl", "name": "homelab", "type": "grafana-postgresql-datasource", "access": "proxy",
    "url": "hl-db:5432", "user": "grafana_ro", "isDefault": True,
    "jsonData": {"database": "homelab", "sslmode": "disable", "postgresVersion": 1700},
    "secureJsonData": {"password": os.environ["GRAFANA_DB_PASSWORD"]},
}
status, _ = call("GET", "/api/datasources/uid/hl")
status, res = call("PUT", "/api/datasources/uid/hl", ds) if status == 200 else call("POST", "/api/datasources", ds)
if status != 200:
    raise SystemExit(f"data source failed: {status} {res}")
status, res = call("GET", "/api/datasources/uid/hl/health")
print("data source:", res.get("message", res))
if res.get("status") != "OK":
    raise SystemExit("cannot reach the database from Grafana")

# --- dashboard -----------------------------------------------------------------
DS = {"type": "grafana-postgresql-datasource", "uid": "hl"}
# CPU rate per row: (usec now - usec before) / seconds between rows / 1e6
CPU = """(cpu_usage_usec - lag(cpu_usage_usec) OVER w)::float
      / NULLIF(extract(epoch FROM ts - lag(ts) OVER w), 0) / 1e6"""


def panel(pid, title, sql, unit, x, y, w=12, h=8, kind="timeseries", fmt="time_series", **extra):
    p = {"id": pid, "type": kind, "title": title, "datasource": DS,
         "gridPos": {"x": x, "y": y, "w": w, "h": h},
         # neutral blue by default (Grafana's default turns values over 80 red)
         "fieldConfig": {"defaults": {"unit": unit, "thresholds": {"mode": "absolute", "steps": [
             {"color": "blue", "value": None}]}}, "overrides": []},
         "targets": [{"refId": "A", "datasource": DS, "format": fmt, "rawQuery": True,
                      "editorMode": "code", "rawSql": sql}]}
    p.update(extra)
    return p


panels = [
    panel(1, "Containers", "SELECT count(DISTINCT name) FROM usage WHERE ts = (SELECT max(ts) FROM usage)",
          "none", 0, 0, w=6, h=4, kind="stat", fmt="table"),
    panel(2, "Last sample (minutes ago)",
          "SELECT round(extract(epoch FROM now() - max(ts)) / 60) FROM usage",
          "none", 6, 0, w=6, h=4, kind="stat", fmt="table",
          options={"colorMode": "background"},
          fieldConfig={"defaults": {"unit": "none", "thresholds": {"mode": "absolute", "steps": [
              {"color": "green", "value": None}, {"color": "orange", "value": 11}, {"color": "red", "value": 20}]}},
              "overrides": []}),
    panel(3, "Samples in range", "SELECT count(*) FROM usage WHERE $__timeFilter(ts)",
          "none", 12, 0, w=6, h=4, kind="stat", fmt="table"),
    panel(4, "RAM in use now (all containers)",
          "SELECT sum(mem_current) FROM usage WHERE ts = (SELECT max(ts) FROM usage)",
          "bytes", 18, 0, w=6, h=4, kind="stat", fmt="table"),
    panel(5, "RAM per container",
          "SELECT ts AS time, name AS metric, mem_current AS value\nFROM usage WHERE $__timeFilter(ts) ORDER BY 1",
          "bytes", 0, 4),
    panel(6, "CPU per container (cores)",
          f"SELECT time, metric, value FROM (\n  SELECT ts AS time, name AS metric, {CPU} AS value\n"
          "  FROM usage WHERE $__timeFilter(ts)\n  WINDOW w AS (PARTITION BY name ORDER BY ts)\n"
          ") s WHERE value >= 0 ORDER BY 1",
          "short", 12, 4),
    panel(7, "RAM as % of limit",
          "SELECT ts AS time, name AS metric, 100.0 * mem_current / mem_limit AS value\n"
          "FROM usage WHERE $__timeFilter(ts) AND mem_limit IS NOT NULL ORDER BY 1",
          "percent", 0, 12, w=24),
    panel(8, "Over-reservation (limit vs highest use in range)",
          "SELECT name AS container,\n       max(mem_limit) AS \"limit\",\n       max(mem_current) AS used_max,\n"
          "       max(mem_peak) AS peak_since_start,\n"
          "       round(max(mem_limit)::numeric / NULLIF(max(mem_current), 0), 1) AS times_over\n"
          "FROM usage WHERE $__timeFilter(ts) GROUP BY name ORDER BY times_over DESC NULLS LAST",
          "bytes", 0, 20, w=24, kind="table", fmt="table",
          fieldConfig={"defaults": {"unit": "bytes"}, "overrides": [
              {"matcher": {"id": "byName", "options": "times_over"}, "properties": [{"id": "unit", "value": "none"}]},
              {"matcher": {"id": "byName", "options": "container"}, "properties": [{"id": "unit", "value": "string"}]}]}),
]
dash = {"uid": "homelab", "title": "Homelab", "tags": ["homelab"], "timezone": "browser",
        "refresh": "5m", "time": {"from": "now-24h", "to": "now"}, "schemaVersion": 39, "panels": panels}
status, res = call("POST", "/api/dashboards/db", {"dashboard": dash, "overwrite": True})
if status != 200:
    raise SystemExit(f"dashboard failed: {status} {res}")
print("dashboard:", res.get("url"))
PY

# 5. Make it reachable from your tailnet only (not Funnel).
if command -v tailscale >/dev/null; then
  if tailscale serve status 2>/dev/null | grep -q '127.0.0.1:3001'; then
    echo "==> tailscale serve already set"
  else
    echo "==> tailscale serve :8443 -> Grafana (tailnet only; asks for sudo)"
    sudo tailscale serve --bg --https=8443 http://127.0.0.1:3001
  fi
  host=$(tailscale status --json 2>/dev/null | python3 -c 'import sys,json;print(json.load(sys.stdin)["Self"]["DNSName"].rstrip("."))' 2>/dev/null || true)
  echo
  echo "Open: https://${host:-<this-machine>.ts.net}:8443/d/homelab   (from a device on Tailscale)"
fi
echo "Login: admin / the GRAFANA_ADMIN_PASSWORD line in .env"
