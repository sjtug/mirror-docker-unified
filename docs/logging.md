# Logging & Access-Log Pipelines

Mirror hosts run two complementary log pipelines: edge Caddy access-log forwarding to NJU's `mirrorz-log` collector, and centralized mirror-stack log shipping to ClickHouse on `g-storage`.

## 1. Edge Access Logs -> NJU `mirrorz-log` (`vector.service`)

- **Source ([`nix/modules/mirror-host/observability.nix`](../nix/modules/mirror-host/observability.nix)):** Caddy writes structured JSON access logs to `/var/lib/mirror/caddy/log/mirrorz/access.log` (mounted at `/var/log/caddy` inside both `caddy` and `vector`).
- **Adapter (`vector/`):** The containerized Vector pipeline converts nested Caddy JSON into the flat `mirrorz-log` schema, stamps `org=sjtug` and `server=<site>`, and forwards events over mTLS (`VECTOR_REQUIRE_CENTRAL_FORWARDING=true`, failing closed if `/etc/mirrorz/vector/tls/{ca.crt,client.crt,client.key}` are missing).
- **Parse-error & buffer safety:** Invalid Caddy JSON is isolated to `/var/lib/mirror/vector/parse-errors-YYYY-MM-DD.log`. Vector maintains file checkpoints and an at-least-once 4 GiB disk buffer under `/var/lib/mirror/vector` (preserve across restarts and upgrades).
- **Local metrics:** Vector exposes bounded per-repository Prometheus metrics on port `9598`, published by Caddy under authenticated `/monitor/vector/metrics` (see [`mirror-alerts.yml`](../hosts/g-storage/prometheus/rules/mirror-alerts.yml) and [`vector/README.md`](../vector/README.md) for the exact schema and label contract).

Validate the edge Vector configuration locally:

```sh
make vector-check
```

## 2. Centralized Mirror Stack Logs -> `g-storage` Vector -> ClickHouse

- **Mirror host shipper (`mirror-log-shipper.service` — [`nix/modules/mirror-host/log-shipper.nix`](../nix/modules/mirror-host/log-shipper.nix)):**
  - Runs native `pkgs.vector` with disk buffer/state under `/var/lib/mirror/log-shipper`.
  - Collects mirror-stack sources only (host OS `rsyslog` is not ingested):
    1. `journald` from all mirror Quadlet containers and host mirror systemd units (preserving `unit` and `_SYSTEMD_INVOCATION_ID`, including Caddy Cerberus zap logs and structured JSON stderr logs from `rsync-gateway`),
    2. Ephemeral Sisyphus sync worker containers (`sisyphus-sync@<instance>.service` via `_SYSTEMD_SLICE = sisyphus-sync.slice`, preserving decoded `worker`, `unit`, and `_SYSTEMD_INVOCATION_ID`),
    3. Caddy WAF / BanDream / `bandwidth_quota` logs (`/var/lib/mirror/caddy/log/waf/*.log`, rolled cleanly by Caddy's built-in `log_roll`),
    4. Caddy HTTP access logs (`/var/lib/mirror/caddy/log/mirrorz/access*.log`).
  - Ships events over Vector v2 with mutual TLS (`/run/secrets/log-tls/{ca.crt,client.crt,client.key}`) to `G_STORAGE_VECTOR_ENDPOINT` (`10.32.36.148:5105`, from [`secrets/mirrors/log-shipper.sops.yaml`](../secrets/mirrors/log-shipper.sops.yaml)).
- **`g-storage` receiver & ClickHouse ([`nix/modules/monitor-host/logs.nix`](../nix/modules/monitor-host/logs.nix)):**
  - `g-storage-vector` (`docker.io/timberio/vector:0.55.0-alpine`, configured by [`hosts/g-storage/config/vector.toml`](../hosts/g-storage/config/vector.toml)) listens on `10.32.36.148:5105`, verifies client certificates signed by `secrets/shared/log-ca.sops.crt`, parses each stream into typed columns (including repository enrichment and splitting `http.handlers.cerberus` logs out of Caddy `journald`), and writes gzip-compressed batches into ClickHouse.
  - `g-storage-clickhouse` (`docker.io/clickhouse/clickhouse-server:25.8-alpine`, backed by `/data/sjtug/clickhouse` on `/dev/sdb1`) stores logs in database `mirror_logs` (schema in [`hosts/g-storage/config/clickhouse/initdb.d/01-mirror-logs.sql`](../hosts/g-storage/config/clickhouse/initdb.d/01-mirror-logs.sql)):
    - `mirror_logs.caddy_access` — typed HTTP access logs (`180d` retention, `ZSTD(12)` recompression after `7d`, plus `mirror_logs.caddy_access_hourly` 3-year rollup via `AggregatingMergeTree`),
    - `mirror_logs.caddy_security_events` — WAF, BanDream, `bandwidth_quota`, and Cerberus events (`365d` retention, `ZSTD(12)` after `7d`),
    - `mirror_logs.sisyphus_sync_logs` — ephemeral Sisyphus sync worker runs ordered by `(host, worker, invocation_id, ts)` (`90d` retention, `ZSTD(12)` after `7d`),
    - `mirror_logs.service_logs` — remaining mirror stack `journald` units (`90d` retention, `ZSTD(12)` after `7d`),
    - `mirror_logs.sisyphus_all_logs` — view combining `sisyphus_sync_logs` and `service_logs WHERE service = 'sisyphus'` for Grafana.
  - ClickHouse exposes Prometheus metrics on internal `clickhouse:9363/metrics` and loopback-only HTTP SQL on `127.0.0.1:8123` (use `podman exec -it g-storage-clickhouse clickhouse-client` for native CLI). Grafana connects as read-only user `grafana` (`readonly=2`) using the offline-mounted `grafana-clickhouse-datasource` plugin.
