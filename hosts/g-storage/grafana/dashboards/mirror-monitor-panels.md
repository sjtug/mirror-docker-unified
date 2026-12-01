# Mirror monitoring Grafana panels

Grafana is the human-facing UI while Prometheus remains internal to the Docker
network. The Prometheus datasource and `Mirror Monitor Overview` dashboard are
provisioned from this directory.

## Host overview: `g-storage`, `mirror-siyuan`, `mirror-zhiyuan`

- CPU busy: `100 * (1 - avg by (host) (rate(node_cpu_seconds_total{mode="idle",job=~"node_exporter_mirrors|node_exporter_g_storage"}[5m])))`
- Memory used: `100 * (1 - (node_memory_MemAvailable_bytes{job=~"node_exporter_mirrors|node_exporter_g_storage"} / node_memory_MemTotal_bytes{job=~"node_exporter_mirrors|node_exporter_g_storage"}))`
- Filesystem used: `100 * (1 - node_filesystem_avail_bytes{job=~"node_exporter_mirrors|node_exporter_g_storage",fstype!~"tmpfs|devtmpfs|overlay|squashfs|proc|sysfs|cgroup2?"} / node_filesystem_size_bytes{job=~"node_exporter_mirrors|node_exporter_g_storage",fstype!~"tmpfs|devtmpfs|overlay|squashfs|proc|sysfs|cgroup2?"})`
- Disk read/write throughput: `rate(node_disk_read_bytes_total{job=~"node_exporter_mirrors|node_exporter_g_storage"}[5m])` and `rate(node_disk_written_bytes_total{job=~"node_exporter_mirrors|node_exporter_g_storage"}[5m])`
- Disk I/O time: `rate(node_disk_io_time_seconds_total{job=~"node_exporter_mirrors|node_exporter_g_storage"}[5m])`
- `/nix/store` size: `nix_store_size_bytes{job=~"node_exporter_mirrors|node_exporter_g_storage"}` (plus `nix_store_entries`, `nix_store_size_scan_duration_seconds`, `nix_store_size_scan_timestamp_seconds`, and `nix_store_size_collector_success` from `nix-store-size-textfile.timer` on all hosts)

## Docker/cAdvisor

- Container CPU: `sum by (host, name) (rate(container_cpu_usage_seconds_total{job="cadvisor_mirrors",name!=""}[5m]))`
- Container memory: `container_memory_working_set_bytes{job="cadvisor_mirrors",name!=""}`
- Container availability: `up{job="cadvisor_mirrors"}`

## HTTP/HTTPS endpoint health

- Probe success: `probe_success{job=~"blackbox_public_http|blackbox_monitor_auth"}`
- Probe duration: `probe_duration_seconds{job=~"blackbox_public_http|blackbox_monitor_auth"}`
- TLS expiry: `probe_ssl_earliest_cert_expiry{job=~"blackbox_public_http|blackbox_monitor_auth"} - time()`

## Service exporters

- Target availability: `up{job=~"caddy_mirrors|sisyphus_mirrors|mirror_intel_mirrors|rsync_gateway_mirrors"}`
- Caddy response throughput: `sum by (host) (rate(caddy_http_response_size_bytes_sum{job="caddy_mirrors"}[5m]))`
- Caddy request rate: `sum by (host) (rate(caddy_http_requests_total{job="caddy_mirrors"}[5m]))`

## ext4 over iSCSI (LIO + dm-multipath) health

- Client collector: `mirror_siyuan_iscsi_collector_success`
- Alerting mount state: `mirror_siyuan_data55t_mount_ok` (mounted `rw` + bounded write probe passes), `mirror_siyuan_data55t_writable`, `mirror_siyuan_ext4_errors`, `mirror_siyuan_scsi_io_errors`
- Multipath state: `mirror_siyuan_multipath_service_active`, `mirror_siyuan_multipath_active`, `mirror_siyuan_multipath_queue_if_no_path`, `mirror_siyuan_multipath_total_paths`, `mirror_siyuan_multipath_active_paths`
- Diagnostic mount state: `mirror_siyuan_iscsi_mount_present`, `mirror_siyuan_iscsi_mount_rw`, `mirror_siyuan_iscsi_fs_type_ext4`, `mirror_siyuan_iscsi_mount_source_matches`
- Diagnostic session state: `mirror_siyuan_iscsi_session_logged_in`, `mirror_siyuan_iscsi_connection_up`
- Server state (kernel LIO `iblock` / legacy `tgt`): `mirror_storage_iscsi_backend_lio`, `mirror_storage_iscsi_iblock`, `mirror_storage_tgt_service_active`, `mirror_storage_tgt_target_ready`, `mirror_storage_tgt_lun_online`, `mirror_storage_tgt_lun_readonly`
- Active initiators: `mirror_storage_tgt_active_nexus`, `mirror_storage_tgt_active_connections`

## Mirror Intel cache size

Both mirror-intel instances expose their configured `buffer_path` size directly
through the existing `/monitor/mirror-intel/metrics` scrape:

`mirror_intel_cache_size_bytes{job="mirror_intel_mirrors",host=~"mirror-siyuan|mirror-zhiyuan"}`

The provisioned `Mirror Intel cache size` panel shows both hosts. Scan success
and last-success time are available as `mirror_intel_cache_size_scan_success`
and `mirror_intel_cache_size_scan_timestamp_seconds`; no host-side textfile or
SSH collector is required for this cache metric.

## Per-repository size and downloads

Both mirror hosts run the local repository-size textfile collector. The
`Largest repositories` panel uses:

`topk(20, mirror_repo_size_bytes{job="node_exporter_mirrors"})`

Edge Vector derives the repository from each Caddy URL and exports bounded
log-derived metrics through `/monitor/vector/metrics`:

- `mirror_repo_requests_total{repo,method,status_class}`;
- `mirror_repo_download_bytes_total{repo}` for successful 2xx GET responses;
- `mirror_repo_response_time_seconds{repo}`.

The overview's `Repository download throughput` panel uses:

`topk(20, sum by (host, repo) (rate(mirror_repo_download_bytes_total{job="vector_mirrors",repo!="_other"}[5m])))`

The dedicated provisioned `Mirror Repository Traffic` dashboard adds host,
repository, and Sisyphus worker selectors, selected-range totals, request and
download-byte share pie charts, per-repository request and throughput trends,
status and method patterns, p95 response time, repository storage share from the
textfile collectors, download turnover relative to stored size, and an
integrated `Sisyphus sync jobs` section (scheduler status, active/queued/retrying/failing
workers, active job duration, cycle & attempt outcomes, cgroup memory/CPU/I/O,
duration quantiles, and a per-worker health & staleness table) with a link to
`Mirror Sync Jobs (Sisyphus)` for live ClickHouse logs. It reads only bounded Prometheus
labels and covers both `mirror-siyuan` and `mirror-zhiyuan`.

The first URL path segment is the repository label; `/git/<repo>/...` is
normalized to `/git/<repo>`. Root, `/monitor/`, `/sisyphus/`, and `/lug/` requests are
excluded. Unknown repository paths use `_other`, methods are reduced to `GET`,
`HEAD`, or `OTHER`, and statuses are reduced to HTTP classes.

## Sisyphus sync jobs & worker observability

The provisioned `Mirror Sync Jobs (Sisyphus)` dashboard (`hosts/g-storage/grafana/dashboards/json/mirror-sync-jobs.json`) pairs Prometheus metrics scraped from `/monitor/sisyphus` (`job="sisyphus_mirrors"`) with ClickHouse logs (`mirror_logs.sisyphus_all_logs`, filterable by `Host`, `Worker`, `Level`, `Invocation ID`, and `Log Search`), while `Mirror Log Analytics (ClickHouse)` (`hosts/g-storage/grafana/dashboards/json/mirror-logs-analytics.json`) provides interactive filter bars (`Host`, `Repo`, `Security Component`, `Worker`, `Service`, `Level`, `Client IP / CIDR`, and `Search`) across Caddy access requests, WAF/BanDream/Cerberus security events, Sisyphus sync worker logs, mirror stack `journald` service logs (`mirror_logs.service_logs`), and MergeTree compression ratios:

- Scheduler state & queue gauges: `sisyphus_manager_running`, `sisyphus_manager_concurrent_limit`, `sisyphus_manager_active_workers`, `sisyphus_manager_queued_workers`, `sisyphus_manager_retrying_workers`, `sisyphus_manager_total_workers`, `sisyphus_manager_config_reload_timestamp_seconds`.
- Per-worker runtime & cgroup metrics (for enabled non-external workers): `sisyphus_worker_running`, `sisyphus_worker_queued`, `sisyphus_worker_retrying`, `sisyphus_worker_current_duration_seconds`, `sisyphus_worker_memory_anon_bytes` (process RSS/heap from cgroup v2 `memory.stat` `anon`), `sisyphus_worker_memory_bytes` (total cgroup `MemoryCurrent` including reclaimable page and VFS slab cache), `sisyphus_worker_cpu_seconds`, `sisyphus_worker_io_read_bytes`, `sisyphus_worker_io_write_bytes`, `sisyphus_worker_tasks_current`.
- Outcome counters & histograms: legacy `success_sync{worker}` / `fail_sync{worker}`, per-attempt `sisyphus_worker_attempts_total{worker,result}` & `sisyphus_sync_attempt_duration_seconds{result}`, per-cycle `sisyphus_worker_sync_runs_total{worker,result}` & `sisyphus_sync_duration_seconds{result}`, plus missing-record counter `sisyphus_runlog_record_missing_total{worker}` (pre-initialized to `0` per worker so `MirrorSisyphusRunRecordMissing` fires on the first incident).
- Health & staleness gauges: `sisyphus_worker_last_result`, `sisyphus_worker_last_exit_code`, `sisyphus_worker_last_start_timestamp_seconds`, `sisyphus_worker_last_finish_timestamp_seconds`, `sisyphus_worker_last_success_timestamp_seconds`, `sisyphus_worker_last_duration_seconds`, `sisyphus_worker_interval_seconds`, `sisyphus_worker_retry_attempt`, `sisyphus_worker_consecutive_failures`.

## Alerts

- Active: `ALERTS{alertstate="firing"}`
- Pending: `ALERTS{alertstate="pending"}`
