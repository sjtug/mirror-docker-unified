CREATE DATABASE IF NOT EXISTS mirror_logs;

-- 1. Caddy HTTP access logs across mirror-siyuan, mirror-zhiyuan, and mirror-ftp.
-- High-locality ORDER BY clusters repeated (host, repo, status, client_ip) rows;
-- default-codec columns start at ZSTD(3) and recompress to ZSTD(12) after 7 days.
CREATE TABLE IF NOT EXISTS mirror_logs.caddy_access
(
    ts                 DateTime64(3, 'UTC') CODEC(DoubleDelta, ZSTD(6)),
    host               LowCardinality(String),
    http_host          LowCardinality(String),
    repo               LowCardinality(String),
    client_ip          IPv6,
    server_ip          IPv6,
    server_port        UInt16 CODEC(T64, ZSTD(6)),
    method             LowCardinality(String),
    scheme             LowCardinality(String),
    proto              LowCardinality(String),
    status             UInt16 CODEC(T64, ZSTD(6)),
    size               UInt64 CODEC(T64, ZSTD(6)),
    duration_ms        UInt32 CODEC(T64, ZSTD(6)),
    uri                String,
    user_agent         String,
    referer            String,
    content_type       LowCardinality(String),
    request_id         String,
    upstream_addr      LowCardinality(String),
    upstream_header_ms UInt32 CODEC(T64, ZSTD(6)),
    upstream_resp_ms   UInt32 CODEC(T64, ZSTD(6)),
    cerberus_sec       LowCardinality(String),
    cerberus_reason    LowCardinality(String),
    has_range          UInt8 CODEC(T64, ZSTD(6)),
    INDEX idx_request_id request_id TYPE bloom_filter(0.01) GRANULARITY 4
)
ENGINE = MergeTree
PARTITION BY toYYYYMM(ts)
ORDER BY (host, repo, status, toStartOfHour(ts), client_ip, ts)
TTL
    toDateTime(ts) + INTERVAL 7 DAY RECOMPRESS CODEC(ZSTD(12)),
    toDateTime(ts) + INTERVAL 180 DAY DELETE
SETTINGS index_granularity = 8192, ttl_only_drop_parts = 1;

ALTER TABLE mirror_logs.caddy_access
    ADD COLUMN IF NOT EXISTS cerberus_reason LowCardinality(String) AFTER cerberus_sec;
ALTER TABLE mirror_logs.caddy_access
    ADD INDEX IF NOT EXISTS idx_request_id request_id TYPE bloom_filter(0.01) GRANULARITY 4;

-- Long-term hourly traffic & unique-IP rollup (kept 3 years in minimal space).
CREATE TABLE IF NOT EXISTS mirror_logs.caddy_access_hourly
(
    hour            DateTime('UTC') CODEC(DoubleDelta, ZSTD(6)),
    host            LowCardinality(String),
    repo            LowCardinality(String),
    status          UInt16 CODEC(T64, ZSTD(6)),
    method          LowCardinality(String),
    cerberus_sec    LowCardinality(String),
    requests        SimpleAggregateFunction(sum, UInt64),
    bytes           SimpleAggregateFunction(sum, UInt64),
    duration_ms_sum SimpleAggregateFunction(sum, UInt64),
    uniq_ips        AggregateFunction(uniqHLL12, IPv6)
)
ENGINE = AggregatingMergeTree
PARTITION BY toYYYYMM(hour)
ORDER BY (host, repo, status, method, cerberus_sec, hour)
TTL
    hour + INTERVAL 30 DAY RECOMPRESS CODEC(ZSTD(12)),
    hour + INTERVAL 1095 DAY DELETE
SETTINGS index_granularity = 8192, ttl_only_drop_parts = 1;

CREATE MATERIALIZED VIEW IF NOT EXISTS mirror_logs.caddy_access_hourly_mv
TO mirror_logs.caddy_access_hourly
AS
SELECT
    toStartOfHour(ts) AS hour,
    host,
    repo,
    status,
    method,
    cerberus_sec,
    count() AS requests,
    sum(size) AS bytes,
    sum(toUInt64(duration_ms)) AS duration_ms_sum,
    uniqHLL12State(client_ip) AS uniq_ips
FROM mirror_logs.caddy_access
GROUP BY hour, host, repo, status, method, cerberus_sec;

-- 2. Caddy security events: WAF, BanDream, bandwidth_quota, and Cerberus PoW logs.
CREATE TABLE IF NOT EXISTS mirror_logs.caddy_security_events
(
    ts          DateTime64(3, 'UTC') CODEC(DoubleDelta, ZSTD(6)),
    host        LowCardinality(String),
    component   LowCardinality(String),
    level       LowCardinality(String),
    action      LowCardinality(String),
    rule_id     LowCardinality(String),
    reason      LowCardinality(String),
    request_id  String,
    client_ip   IPv6,
    http_host   LowCardinality(String),
    method      LowCardinality(String),
    uri         String,
    user_agent  String,
    status      UInt16 CODEC(T64, ZSTD(6)),
    score       Int32 CODEC(T64, ZSTD(6)),
    message     String,
    extra       String,
    INDEX idx_request_id request_id TYPE bloom_filter(0.01) GRANULARITY 4
)
ENGINE = MergeTree
PARTITION BY toYYYYMM(ts)
ORDER BY (host, component, action, rule_id, toStartOfHour(ts), client_ip, ts)
TTL
    toDateTime(ts) + INTERVAL 7 DAY RECOMPRESS CODEC(ZSTD(12)),
    toDateTime(ts) + INTERVAL 365 DAY DELETE
SETTINGS index_granularity = 8192, ttl_only_drop_parts = 1;

ALTER TABLE mirror_logs.caddy_security_events
    ADD COLUMN IF NOT EXISTS request_id String AFTER reason;
ALTER TABLE mirror_logs.caddy_security_events
    ADD INDEX IF NOT EXISTS idx_request_id request_id TYPE bloom_filter(0.01) GRANULARITY 4;

-- 3. Ephemeral Sisyphus sync worker container logs (sisyphus-sync@<instance>.service).
-- Ordering by (host, worker, invocation_id, ts) keeps every job run contiguous on disk.
CREATE TABLE IF NOT EXISTS mirror_logs.sisyphus_sync_logs
(
    ts            DateTime64(3, 'UTC') CODEC(DoubleDelta, ZSTD(6)),
    host          LowCardinality(String),
    worker        LowCardinality(String),
    invocation_id String,
    unit          LowCardinality(String),
    level         LowCardinality(String),
    message       String
)
ENGINE = MergeTree
PARTITION BY toYYYYMM(ts)
ORDER BY (host, worker, invocation_id, ts)
TTL
    toDateTime(ts) + INTERVAL 7 DAY RECOMPRESS CODEC(ZSTD(12)),
    toDateTime(ts) + INTERVAL 90 DAY DELETE
SETTINGS index_granularity = 8192, ttl_only_drop_parts = 1;

-- 4. Mirror stack service logs from journald (sisyphus, caddy non-cerberus,
-- rsync-gateway, mirror-intel, frontend, git-backend, mihomo, vector, cadvisor).
CREATE TABLE IF NOT EXISTS mirror_logs.service_logs
(
    ts            DateTime64(3, 'UTC') CODEC(DoubleDelta, ZSTD(6)),
    host          LowCardinality(String),
    job           LowCardinality(String),
    service       LowCardinality(String),
    unit          LowCardinality(String),
    invocation_id String,
    level         LowCardinality(String),
    message       String
)
ENGINE = MergeTree
PARTITION BY toYYYYMM(ts)
ORDER BY (host, service, level, ts)
TTL
    toDateTime(ts) + INTERVAL 7 DAY RECOMPRESS CODEC(ZSTD(12)),
    toDateTime(ts) + INTERVAL 90 DAY DELETE
SETTINGS index_granularity = 8192, ttl_only_drop_parts = 1;

-- Unified Sisyphus scheduler + sync worker view for Grafana's Mirror Sync Jobs dashboard.
CREATE OR REPLACE VIEW mirror_logs.sisyphus_all_logs AS
SELECT
    ts,
    host,
    'sisyphus-sync' AS service,
    worker,
    invocation_id,
    level,
    message
FROM mirror_logs.sisyphus_sync_logs
UNION ALL
SELECT
    ts,
    host,
    service,
    '' AS worker,
    invocation_id,
    level,
    message
FROM mirror_logs.service_logs
WHERE service = 'sisyphus';
