CREATE TABLE IF NOT EXISTS usage (
  ts              timestamptz NOT NULL,   -- collection time, rounded down to 5 minutes
  name            text        NOT NULL,   -- container name
  mem_current     bigint,                 -- bytes in use now
  mem_peak        bigint,                 -- highest bytes since the container started
  mem_limit       bigint,                 -- bytes, NULL = no limit
  cpu_usage_usec  bigint,                 -- cumulative CPU time; diff two rows for a rate
  PRIMARY KEY (ts, name)                  -- one row per container per 5-minute bucket
);
