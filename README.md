# mirror-docker-unified

Declarative Nix configurations (`system-manager` + `quadlet-nix` + `sops-nix`) and container definitions for all SJTUG mirror and monitoring hosts (`mirror-siyuan`, `mirror-zhiyuan`, `g-storage`).

![Cluster Architecture](docs/images/arch-overview.png)

## Documentation

| Topic                                                                    | Description                                                                                                           |
| ------------------------------------------------------------------------ | --------------------------------------------------------------------------------------------------------------------- |
| [`docs/deployment.md`](docs/deployment.md)                               | Builds, `deploy-rs` deployments, post-deploy verification, rollback & cleanup                                         |
| [`docs/secrets.md`](docs/secrets.md)                                     | `sops-nix` key layout, PAT rotation, and host-local `/var/lib/mirror/` state                                          |
| [`docs/mirror-host.md`](docs/mirror-host.md)                             | Mirror stack, build-time Caddy/gateway generation, WAF/quota plugins, `diskus`                                        |
| [`docs/sisyphus-schema-packaging.md`](docs/sisyphus-schema-packaging.md) | Nix packaging & local `sisyphusSrc` override for the `sisyphus_schema` PyO3 Python binding                            |
| [`docs/logging.md`](docs/logging.md)                                     | Edge NJU `mirrorz-log` pipeline and centralized `mirror-log-shipper` -> Loki                                          |
| [`docs/monitoring.md`](docs/monitoring.md)                               | `g-storage` Prometheus, Alertmanager, Grafana, Blackbox, and host collectors                                          |
| [`hosts/g-storage/README.md`](hosts/g-storage/README.md)                 | `g-storage` host profile entry point                                                                                  |
| [`vector/README.md`](vector/README.md)                                   | Edge Caddy-to-`mirrorz-log` field and metric contract                                                                 |
| [`docs/migration.md`](docs/migration.md)                                 | Historical `mirror-siyuan` cloud migration notes ([GitHub Wiki](https://github.com/sjtug/mirror-docker-unified/wiki)) |

## Managed hosts

| Host profile       | Host directory          | SSH target               | Role                                                                         |
| ------------------ | ----------------------- | ------------------------ | ---------------------------------------------------------------------------- |
| `.#mirror-siyuan`  | `hosts/mirror-siyuan/`  | `comonad@mirror-siyuan`  | `mirror.sjtu.edu.cn` mirror stack + local collectors                         |
| `.#mirror-zhiyuan` | `hosts/mirror-zhiyuan/` | `comonad@mirror-zhiyuan` | `mirrors.sjtug.sjtu.edu.cn` mirror stack + local collector                   |
| `.#g-storage`      | `hosts/g-storage/`      | `sjtug@g-storage`        | Prometheus/Grafana/Alertmanager/Loki/Vector monitoring stack + tgt collector |

## Quick start

Install Nix via <https://nixos.org/download/> or <https://lix.systems/install/>, then run:

```sh
make check                # Run full nix flake check (formatting, pre-commit, SOPS, deploy checks)
make build-systems        # Build and validate all 3 systemConfigs + generators
make deploy-g-storage     # Deploy g-storage via deploy-rs (magic rollback)
make deploy-zhiyuan       # Deploy mirror-zhiyuan via deploy-rs
make deploy-siyuan        # Deploy mirror-siyuan via deploy-rs
make format               # Format repository with nix fmt
make help                 # List all Make targets
```

## Repository layout

```sh
.
├── caddy             # local Caddyfile & shared Caddy WAF policy
├── caddy-gen         # build-time Caddyfile / repositories generator
├── common            # shared network config (gai.conf)
├── docs              # topic documentation & architecture diagrams
├── gateway-gen       # build-time rsync-gateway TOML generator
├── git-backend       # git backend scripts & go-queue
├── hosts             # per-host system-manager profiles (g-storage/, mirror-siyuan/, mirror-zhiyuan/)
├── sisyphus          # shared Sisyphus worker scripts & SSH defaults
├── mirror-intel      # mirror-intel config
├── nix               # Nix packages, nix2container images, libraries & system-manager modules
├── scripts           # collector & credential rotation CLIs
├── secrets           # shared & maintainer SOPS secrets
└── vector            # shared edge Caddy access-log forwarding config & check script
```

## License

Apache 2.0
