# Secrets (`sops-nix`) & Host-Local Mutable State

All mirror and monitoring runtime secrets are stored encrypted in Git with SOPS and decrypted declaratively at boot and on `system-manager switch` via [`sops-nix`](https://github.com/Mic92/sops-nix).

## Rotating `git.sjtu.edu.cn` Credentials

[`secrets/mirrors/git-credentials.sops`](../secrets/mirrors/git-credentials.sops) stores the shared `git.sjtu.edu.cn` PAT mounted read-only at `/root/.git-credentials` inside Sisyphus workers. To inspect or self-rotate it via [`scripts/rotate-gitlab-credentials.py`](../scripts/rotate-gitlab-credentials.py):

```sh
# Inspect current PAT metadata without rotating
make rotate-git-credentials-dry-run

# Rotate PAT in place and re-encrypt with SOPS
make rotate-git-credentials
```

After rotation, re-deploy both mirror hosts (`make deploy-siyuan` and `make deploy-zhiyuan`) so `sops-install-secrets` updates `/run/secrets/mirror/git-credentials`. Worker-only secrets (`git-credentials`, `lug-secrets.sh`, `mirror-clone.env`, `gcp-credentials`, `ssh/*`, and the Sisyphus mounts of `pg.env`/`mirror-intel.env`) do not restart `sisyphus.service` or interrupt running `sisyphus-sync@*.service` jobs; each sync worker reads the updated secret file automatically on its next run.

## Host-Local Mutable Runtime State

Runtime state and operator-editable files live under FHS paths provisioned by `systemd.tmpfiles.rules`:

- `/var/lib/mirror/caddy/{data,config,log}` — Caddy TLS/ACME state, `bandwidth-quota.db` and `/data/bandwidth-quota-backups` (container `/data`), access logs (`/mirrorz/access.log`), and WAF logs (`/waf/waf.log`)
- `/var/lib/mirror/caddy/well-known` — mutable `/.well-known/*` verification files served by Caddy (configurable via `mirror.caddy.wellKnownDir`)
- `/var/lib/mirror/caddy/waf/blacklist` — mutable Caddy WAF IP/DNS blacklists and whitelists (configurable via `mirror.caddy.plugins.waf.blacklistDir`)
- `/var/lib/mirror/caddy/ban-dream` — validated BanDream abuse MMDB (`report.mmdb`, refreshed every 5 minutes by `ban-dream-mmdb.timer` and mounted read-only into Caddy at `/etc/caddy/ban-dream:ro`)
- `/var/lib/mirror/{sisyphus,vector,log-shipper}` — Sisyphus checkpoint (`/var/lib/mirror/sisyphus/checkpoint.json`) and durable completion records (`/var/lib/mirror/sisyphus/runs/`), edge NJU Vector 4 GiB disk buffer and checkpoints, and `mirror-log-shipper` disk buffer and checkpoints (preserve across restarts and cutovers)
- `/etc/mirrorz/vector/tls/{ca.crt,client.crt,client.key}` — shared NJU `mirrorz-log` / BanDream mTLS client identity (`CN=sjtu`, configurable via `mirror.vector.tlsDir`, provisioned on `mirror-siyuan`, `mirror-zhiyuan`, and `mirror-ftp`)
