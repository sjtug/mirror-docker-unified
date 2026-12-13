# `g-storage` monitoring host

`hosts/g-storage/` holds the declarative `system-manager` host profile ([`default.nix`](default.nix)) and static monitoring assets imported into [`nix/modules/monitor-host/`](../../nix/modules/monitor-host/default.nix).

## Directory layout

- [`default.nix`](default.nix) — Host module configuration (`prometheus`, `alertmanager`, `grafana`, `clickhouse`, `vector`, `blackbox-exporter`, native `node_exporter`, `mihomo`)
- [`iscsi.nix`](iscsi.nix) — Host-local iSCSI target/backing-store textfile collector (`mirror-monitor-g-storage-textfile.{service,timer}`)
- `g-storage.sops.yaml`, `bot.sops.yaml`, `secrets/` — SOPS-encrypted credentials, mTLS log-server keypair, and runtime coordinates (`runtime.sops.yaml`)
- `config/` — `vector.sops.toml` (SOPS-encrypted) and `clickhouse/{config.d,users.d,initdb.d}` configs (data stored under `/data/sjtug/clickhouse` on `/dev/sdb1`)
- `prometheus/rules/` — [`fleet-alerts.yml`](prometheus/rules/fleet-alerts.yml) (generic fleet rules) and [`sjtug-host-alerts.yml`](prometheus/rules/sjtug-host-alerts.yml) (SJTUG host/storage/iSCSI rules)
- `grafana/` — `grafana.ini`, provisioned datasources/dashboards, and [`mirror-monitor-panels.md`](grafana/dashboards/mirror-monitor-panels.md)
- `scripts/` — `check-configs.sh` and `mirror-monitor-collect-g-storage.sh`

## Quick commands

```sh
# Validate Prometheus/Alertmanager/Blackbox configs, dashboards, and host profile
make g-storage-check

# Deploy to g-storage via deploy-rs (set DEPLOY_FLAGS="--ssh-user USER" if needed)
make deploy-g-storage

# Check host textfile collector timers on g-storage
sudo systemctl list-timers 'mirror-*textfile.timer' --no-pager
```

> **Note:** On `g-storage` (Ubuntu 22.04), always invoke `sudo /run/system-manager/sw/bin/podman` rather than bare `sudo podman` so apt Podman `3.4.4` never creates `bolt_state.db`.

## Detailed documentation

- Monitoring stack, multi-tenant safety, egress proxy, probes & collectors: [`docs/monitoring.md`](../../docs/monitoring.md)
- `sops-nix` secrets & rendered templates: [`docs/secrets.md`](../../docs/secrets.md)
- Centralized mTLS log ingestion -> ClickHouse: [`docs/logging.md`](../../docs/logging.md)
- Deployment, verification, rollback & legacy cleanup: [`docs/deployment.md`](../../docs/deployment.md)
