-- Tiny terminal dashboard: latest RAM, limit and CPU per container.
--   watch -n 60 "docker exec -i hl-db psql -U pipeline -d homelab < dash.sql"
\pset border 2
SELECT name,
       pg_size_pretty(mem_current) AS ram,
       pg_size_pretty(mem_limit)   AS "limit",
       round(100.0 * mem_current / NULLIF(mem_limit, 0), 1) AS pct_of_limit,
       round(cores, 4) AS cores,
       to_char(ts AT TIME ZONE 'Asia/Bangkok', 'HH24:MI') AS at
FROM (
  SELECT *,
         (cpu_usage_usec - lag(cpu_usage_usec) OVER w)
           / extract(epoch FROM ts - lag(ts) OVER w) / 1e6 AS cores,
         row_number() OVER (PARTITION BY name ORDER BY ts DESC) AS rn
  FROM usage
  WINDOW w AS (PARTITION BY name ORDER BY ts)
) s
WHERE rn = 1          -- newest row of each container
ORDER BY mem_current DESC;
