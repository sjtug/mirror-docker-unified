# Deployment, Builds & Operations

All three production hosts are declared under `flake.nix` `systemConfigs` using [`numtide/system-manager`](https://github.com/numtide/system-manager), [`mirkolenz/quadlet-nix`](https://github.com/mirkolenz/quadlet-nix), [`Mic92/sops-nix`](https://github.com/Mic92/sops-nix), and `deploy-rs` (with magic rollback enabled).

> **History & host safety:** For `g-storage` multi-tenant isolation rules, see [`monitoring.md`](monitoring.md#multi-tenant-networking--egress). For historical `mirror-siyuan` migration notes, see [`migration_legacy.md`](migration_legacy.md).

## Build, Validation & Deploy Commands

All top-level workflows are wrapped in [`Makefile`](../Makefile):

### Validation & Config Inspection

```sh
# Run the full flake test suite (formatting, pre-commit, SOPS checks, deploy checks, monitoring configs)
make check

# Build and validate all 3 systemConfigs + core consistency checks
make build-systems

# Focused checks
make g-storage-check
make vector-check
make format

# Inspect build-time generated host configs locally
nix build .#caddyfile-siyuan .#rsync-gateway-siyuan .#repositories-siyuan
nix build .#caddyfile-zhiyuan .#rsync-gateway-zhiyuan .#repositories-zhiyuan
```

### Deployment

```sh
# Deploy remotely from your workstation via deploy-rs (with magic rollback)
make deploy-siyuan
make deploy-zhiyuan
make deploy-g-storage
make deploy-all

# Dry-activate via deploy-rs
make dry-deploy-siyuan
make dry-deploy-zhiyuan
make dry-deploy-g-storage

# Fallback deployment via nix copy + interactive ssh -t sudo
make deploy-ssh-siyuan
make deploy-ssh-zhiyuan
make deploy-ssh-g-storage
```

## Post-Deploy Verification

### On `g-storage`

```sh
sudo systemctl status mihomo podman-docker-user-forward prometheus alertmanager grafana grafana-image-renderer clickhouse blackbox-exporter node_exporter node_exporter.socket vector mirror-monitor-g-storage-textfile.timer --no-pager

# Confirm co-resident tenant services & DOCKER-USER rules remain intact
sudo systemctl is-active docker.service rtslib-fb-targetctl.service nginx.service
sudo iptables -S DOCKER-USER | grep -E '10\.89\.(20|28)\.'

# Health & metric checks
curl -sf http://127.0.0.1:3000/api/health
curl -sf http://127.0.0.1:8123/ping
sudo /run/system-manager/sw/bin/podman exec g-storage-clickhouse clickhouse-client --query "SELECT table, sum(rows) AS rows, formatReadableSize(sum(bytes_on_disk)) AS on_disk, round(sum(data_uncompressed_bytes)/nullIf(sum(data_compressed_bytes),0), 2) AS ratio FROM system.parts WHERE active AND database = 'mirror_logs' GROUP BY table FORMAT PrettyCompact"
sudo /run/system-manager/sw/bin/podman exec g-storage-prometheus promtool check healthy
sudo /run/system-manager/sw/bin/podman exec g-storage-prometheus promtool check ready
sudo /run/system-manager/sw/bin/podman exec -i g-storage-prometheus promtool check metrics < /var/lib/mirror-monitor/textfile_collector/mirror_storage_tgt.prom
```

### On `mirror-zhiyuan` & `mirror-siyuan`

Before first cutover to native `sisyphus.service`, confirm the host firewall allows `172.31.0.0/16` (`host-monitor-net`) to reach `172.31.0.1:{7001,8081}` (matching the existing `172.31.0.1:9100` path for `node_exporter`).

```sh
SITE=zhiyuan # or siyuan

sudo systemctl status mihomo mirror-log-shipper node_exporter node_exporter.socket caddy frontend yadex sisyphus rsyncd rsync-gateway postgres mirror-intel git-backend vector cadvisor mirror-repo-size-textfile.timer --no-pager
# On mirror-siyuan also check:
# sudo systemctl status mirror-siyuan-iscsi-textfile.timer --no-pager

sudo firewall-cmd --get-active-zones
sudo ip6tables -S FORWARD

# Native Sisyphus control, listener isolation, and active sync worker units
sudo sisyphus ctl status
sudo systemctl list-units 'sisyphus-sync@*.service' --all --no-pager
sudo stat -c '%a %U:%G %n' /run/sisyphus/sisyphus.sock # expected: 600 root:root

# Container connectivity (Caddy -> host Sisyphus summary/exporter and node_exporter)
sudo /run/system-manager/sw/bin/podman exec "${SITE}-caddy" curl -sf http://172.31.0.1:7001/sisyphus/v1/manager/summary | head -c 200
sudo /run/system-manager/sw/bin/podman exec "${SITE}-caddy" curl -s -o /dev/null -w '%{http_code}\n' http://172.31.0.1:7001/sisyphus/v1/admin/workers # expected: 403
sudo /run/system-manager/sw/bin/podman exec "${SITE}-caddy" curl -sf http://172.31.0.1:8081/metrics | head -n 5
sudo /run/system-manager/sw/bin/podman exec "${SITE}-caddy" curl -sf http://172.31.0.1:9100/metrics | head -n 5

sudo journalctl -u sisyphus -u vector -u mirror-log-shipper -n 50 --no-pager
```

External endpoint checks (IPv4 and IPv6; repeat after `sudo firewall-cmd --reload`):

```sh
curl -I -4 --resolve "$SITE_DOMAIN:80:$TARGET_V4" "http://$SITE_DOMAIN/test/"
curl -fsS -4 --resolve "$SITE_DOMAIN:443:$TARGET_V4" "https://$SITE_DOMAIN/test/test.txt"
curl -I -6 --resolve "$SITE_DOMAIN:80:$TARGET_V6" "http://$SITE_DOMAIN/test/"
curl -fsS -6 --resolve "$SITE_DOMAIN:443:$TARGET_V6" "https://$SITE_DOMAIN/test/test.txt"
rsync --list-only "rsync://$TARGET_V4/"
rsync --list-only "rsync://[$TARGET_V6]/"
```

## Rollback & Post-Cutover Cleanup

- **Automatic rollback (`deploy-rs`):** Reverts `/nix/var/nix/profiles/deploy-system-manager` automatically if activation fails or `magicRollback` does not confirm SSH within `60s`.
- **Post-cutover cleanup (after >= 48h stable operation):** Remove retired legacy artifacts when no longer needed:
  - `/usr/local/bin/mirror-repo-size-collector`, `/usr/local/sbin/mirror-siyuan-iscsi-metrics`, `/usr/local/sbin/mirror-monitor-collect-g-storage.sh`
  - Leftover checkouts `/opt/mirror-ng`, `/home/sjtug/{mirror-ng,mirror-docker-siyuan,mirrors-docker-staging}`, `/opt/mirror-docker-{zhiyuan,siyuan}`
  - `/root/pre-deploy-backup/` and obsolete legacy `:5104` rules on `g-storage`
