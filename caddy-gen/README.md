# caddy-gen

Build-time Caddyfile and repository manifest generator for SJTUG mirrors (`mirror-siyuan`, `mirror-zhiyuan`, `mirror-ftp`).

`caddy-gen` is invoked at Nix build time by `nix/modules/mirror-host/caddy/default.nix` with a Nix-composed JSON `--spec` and writes three validated artifacts into `-o/--output`:

- `Caddyfile`: full site configuration validated with `caddy validate --adapter caddyfile`;
- `repositories.csv`: bounded repository labels mounted into edge Vector;
- `local-repositories.txt`: local top-level repository names read by `mirror-repo-size-collector`.

Inspect generated artifacts locally with:

```sh
nix build .#caddyfile-siyuan .#caddyfile-zhiyuan .#caddyfile-ftp
nix build .#repositories-siyuan .#repositories-zhiyuan .#repositories-ftp
```

## Security & Middleware Plugins

WAF (`caddy-waf`), download byte quotas (`bandwidth_quota`), and PoW challenges (`cerberus`) are composed declaratively via Nix submodules under `nix/modules/mirror-host/caddy/plugins/` and injected into `caddy-gen` through `spec.global_nodes` and `spec.site_hooks`:

- **WAF (`waf.nix`)**: loads static JSON rules from `caddy/waf/{general,crawler}-policy.json` (mounted at `/etc/caddy/waf:ro`), reads mutable host IP/DNS lists from `mirror.caddy.blacklistDir` (`/var/lib/mirror/caddy/waf/blacklist` -> `/etc/caddy/waf/blacklist:ro`), and writes rolling JSON logs to `/var/log/caddy/waf/waf.log`.
- **Bandwidth quota (`bandwidth-quota.nix`)**: enforces rolling 5h / 7d / 30d per-`/24` (IPv4) and `/64` (IPv6) download limits on directly served routes, persisting rotating state at `/data/bandwidth-quota.db` and sharing the host whitelist in `mirror.caddy.blacklistDir`.
- **Cerberus (`cerberus.nix`)**: applies proof-of-work challenges to browser-like requests for large archive/ISO files outside `10.0.0.0/8`.

## Repository Schema (`hosts/mirror-<site>/config.kdl`)

Each repository entry in `hosts/mirror-<site>/config.kdl` (layered on top of `sisyphus/templates.kdl` and parsed via the shared Rust/PyO3 `sisyphus_schema` KDL v2.0.0 binding) separates synchronization, serving, and mirrorz metadata into explicit sections:

- `sync` & `sync { args ...; env ... }` (owned by `sisyphus` & `sisyphus exec`)
- `serve` (owned by `caddy-gen` & `gateway-gen`)
- `mirrorz` (owned by `/opt/mirror-workers/bin/mirrorz`)

See [`sisyphus/README.md`](../sisyphus/README.md) for fleet templates and extension rules.

## Synchronization Config (`sync`)

- Standard templated mirror (`(rsync)repo`):
  ```kdl
  (rsync)repo "alpine" interval="1h 36min 40s" source="rsync://rsync.alpinelinux.org/alpine/"
  ```
- External reverse proxy (`sync external`):
  ```kdl
  repo "docker-registry" {
      sync external
      serve proxy proxy-to="https://docker.siyuan.internal.sjtug.org/" subdomain="docker"
  }
  ```
- Hidden redirect entry (served by Caddy, excluded from Sisyphus public summary and MirrorZ):
  ```kdl
  (redir)repo "manjarostable" hidden=#true target="https://mirror.sjtu.edu.cn/manjaro/stable"
  ```

## Serving Config (`serve`)

- `default`: serves files from `serve.path` (defaults to `sync.path`), which must share the same suffix as `name`. Standard repositories under `storage_container_dir` are consolidated into a single `@static_repos` handler that serves regular files and `index.html` directly via Caddy `file_server` (`sendfile`) and delegates directory listings to the `yadex` sidecar (`upstreams.yadex`, falling back to `browse { file_limit 1000 }` when `yadex` is disabled or for custom-root entries).
- `rsync-gateway`: reverse proxies to `rsync-gateway:8000` (uses host `mirror.storage.s3.bucket` by default, or per-repo `serve s3-bucket="..."`).
- `mirror-intel`: reverse proxies to `mirror-intel:8000`.
- `git`: reverse proxies Git Smart/Dumb HTTP requests and bare-repo browser visits (plus `/git/`) to `git-backend`, which serves a static usage guide page on bare repository roots. Entries whose `name` omits `.git` while `path` ends in `.git` also accept `<name>.git` aliases.
- `redir` / `redir-force`: redirects to `serve.target`.
- `proxy`: reverse proxies to `serve.proxy-to` (optional `strip-prefix=#true`).
- `ignore`: sync-only entry (not served by Caddy).
- Optional fields: `subdomain`, `no-redir-http`, `no-direct-serve`, `show-hidden`, `unified` (`"default"` | `"disable"` | `"proxy"`), `extra-directives`. Disk size accounting is decoupled from `unified` and controlled via `mirror.collectors.excludeRepoSizes`.
