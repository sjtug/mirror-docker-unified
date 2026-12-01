# `g-storage` monitoring host

`hosts/g-storage/` holds the declarative `system-manager` host profile ([`default.nix`](default.nix)) and static monitoring assets imported into [`nix/modules/monitor-host/`](../../nix/modules/monitor-host/default.nix).

## Directory layout

- [`default.nix`](default.nix) — Host module configuration (`prometheus`, `alertmanager`, `grafana`, `clickhouse`, `vector`, `blackbox-exporter`, native `node_exporter`, `mihomo`, `tgt` collector)
- `g-storage.sops.yaml`, `bot.sops.yaml`, `secrets/` — SOPS-encrypted credentials and mTLS log-server keypair
- `config/` — `vector.toml` and `clickhouse/{config.d,users.d,initdb.d}` configs (data stored under `/data/sjtug/clickhouse` on `/dev/sdb1`)
- `prometheus/rules/` — [`mirror-alerts.yml`](prometheus/rules/mirror-alerts.yml) alert rules
- `grafana/` — `grafana.ini`, provisioned datasources/dashboards, and [`mirror-monitor-panels.md`](grafana/dashboards/mirror-monitor-panels.md)
- `scripts/` — `check-configs.sh` and `mirror-monitor-collect-g-storage.sh`

## Quick commands

```sh
# Validate Prometheus/Alertmanager/Blackbox configs, dashboards, and host profile
make g-storage-check

# Deploy to sjtug@g-storage via deploy-rs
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
