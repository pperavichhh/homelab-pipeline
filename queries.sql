-- Homelab queries. Run all (from the repo folder):
--   docker exec -i hl-db psql -U pipeline -d homelab < queries.sql
\pset null '-'

\echo '=== 1. Latest sample per container ==='
-- DISTINCT ON keeps only the first row per name; ORDER BY makes it the newest.
SELECT DISTINCT ON (name)
       ts, name,
       pg_size_pretty(mem_current) AS ram,      -- bytes -> "45 MB"
       pg_size_pretty(mem_peak)    AS peak,
       pg_size_pretty(mem_limit)   AS "limit"
FROM usage
ORDER BY name, ts DESC;

\echo '=== 2. How much data do we have? ==='
-- One row every 5 minutes = 288 rows per container per day.
SELECT name,
       count(*)           AS samples,
       min(ts)            AS first_seen,
       max(ts)            AS last_seen,
       now() - max(ts)    AS age          -- over ~5 min means collection stopped
FROM usage
GROUP BY name
ORDER BY name;

\echo '=== 3. Memory over-reservation (the main question) ==='
-- limit / highest usage seen. 10x means we reserve 10 times what it ever used.
-- NULLIF avoids dividing by zero; a NULL limit means "no limit set".
SELECT name,
       pg_size_pretty(max(mem_limit))   AS "limit",
       pg_size_pretty(max(mem_current)) AS used_max,
       round(max(mem_limit)::numeric / NULLIF(max(mem_current), 0), 1) AS times_over
FROM usage
GROUP BY name
ORDER BY times_over DESC NULLS LAST;

\echo '=== 4. CPU in cores (last 10 samples) ==='
-- usage_usec only ever grows, so CPU use = difference between two rows.
-- LAG(x) OVER w = value of x in the previous row of the same container.
-- cores = (usec now - usec before) / (seconds between rows) / 1,000,000
SELECT ts, name, cores
FROM (
  SELECT ts, name,
         round((cpu_usage_usec - lag(cpu_usage_usec) OVER w)
               / extract(epoch FROM ts - lag(ts) OVER w) / 1e6, 4) AS cores
  FROM usage
  WINDOW w AS (PARTITION BY name ORDER BY ts)
) s
WHERE cores >= 0          -- a restart resets the counter -> negative diff, drop it
ORDER BY ts DESC
LIMIT 10;

\echo '=== 5. RAM by hour of day (when is it busiest?) ==='
-- Thai time; average and max usage for each hour across all days.
SELECT extract(hour FROM ts AT TIME ZONE 'Asia/Bangkok') AS hour,
       name,
       pg_size_pretty(avg(mem_current)::bigint) AS avg_ram,
       pg_size_pretty(max(mem_current))         AS max_ram
FROM usage
GROUP BY 1, 2
ORDER BY name, hour;

\echo '=== 6. Gaps: 5-minute buckets with no data (last 24 h) ==='
-- generate_series builds every expected bucket; LEFT JOIN finds the missing ones.
SELECT b.ts AS missing_bucket
FROM generate_series(
       date_trunc('hour', now() - interval '24 hours'),
       now() - interval '5 minutes',
       interval '5 minutes') AS b(ts)
LEFT JOIN (SELECT DISTINCT ts FROM usage) u USING (ts)
WHERE u.ts IS NULL
ORDER BY 1;
