# `g-storage` Monitoring Stack & Collectors

The `g-storage` monitoring host profile is defined in [`hosts/g-storage/default.nix`](../hosts/g-storage/default.nix) and implemented by [`nix/modules/monitor-host/`](../nix/modules/monitor-host/default.nix).

For Grafana dashboard query definitions, see [`hosts/g-storage/grafana/dashboards/mirror-monitor-panels.md`](../hosts/g-storage/grafana/dashboards/mirror-monitor-panels.md). For secret template rendering, see [`secrets.md`](secrets.md#declarative-g-storage-config-templates).

## Scraped Mirror Endpoints & IPv6 Blackbox Probes

- **Authenticated scrape endpoints:** Mirror hosts expose Caddy metrics on `/monitor/caddy/metrics` (Caddy injects `Host: localhost:2019` upstream so its admin API accepts scrapes, exporting `caddy_bandwidth_quota_state_*` and HTTP stats) and Vector metrics on `/monitor/vector/metrics`.
- **IPv6 Blackbox probes:** Explicit IPv6-only probes (`http_2xx_3xx_ip6`, `probe-ipv6` bridge `10.89.29.0/24` + `fd03::/64`) are disabled by default because `g-storage` (`eno2`, `10.32.36.148/24`) currently lacks a global IPv6 route. Once IPv6 egress is available, enable `monitor.gStorage.ipv6ProbeNetwork.enable = true` and `monitor.gStorage.prometheus.ipv6ProbeSites = [ "zhiyuan" "siyuan" ]` in [`hosts/g-storage/default.nix`](../hosts/g-storage/default.nix).

## Host `node_exporter` & Textfile Collectors

- **Native `node_exporter` ([`nix/modules/common/node-exporter.nix`](../nix/modules/common/node-exporter.nix)):** Managed on all hosts via `node_exporter.service` + `node_exporter.socket` (`pkgs.prometheus-node-exporter`, unprivileged `DynamicUser=true`, socket-activated with `FreeBind=true` on `127.0.0.1:9100` plus the local Podman gateway — `172.31.0.1:9100` on mirror hosts, `10.89.20.1:9100` on `g-storage`).
- **`g-storage` ([`nix/modules/monitor-host/collectors.nix`](../nix/modules/monitor-host/collectors.nix)):** `mirror-monitor-g-storage-textfile.{service,timer}` runs [`mirror-monitor-collect-g-storage.sh`](../hosts/g-storage/scripts/mirror-monitor-collect-g-storage.sh) every minute (inspecting kernel LIO `iblock` configfs with legacy `tgt` fallback), writing `/var/lib/mirror-monitor/textfile_collector/mirror_storage_tgt.prom`.
- **Mirror hosts:** `mirror-repo-size-textfile.{service,timer}` (`diskus`, daily), `ban-dream-mmdb.{service,timer}` (BanDream MMDB refresh + `ban_dream_mmdb.prom`, every 5 minutes), and `mirror-siyuan-iscsi-textfile.{service,timer}` (`mirror-siyuan`, every minute — iSCSI, `dm-multipath`, ext4 error, and write-probe metrics) write under `/var/lib/node_exporter/textfile_collector/`.

Check timer status on any managed host with:

```sh
sudo systemctl list-timers 'mirror-*textfile.timer' --no-pager
```

## Validation, Deployment & Volume Migration Reference

```sh
# Validate g-storage monitoring configs, alert rules, dashboards, and profile
make g-storage-check

# Deploy g-storage via deploy-rs
make deploy-g-storage
```
