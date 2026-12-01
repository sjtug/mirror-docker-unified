# TODOs

- sync jobs:
  - `mihomo`: Add a healthier secondary proxy endpoint when available.
  - Catch-up verification: confirm newly fixed/re-run jobs (`anaconda`, `voidlinux`, `macports`, `openkylin-cdimage`, `pop-os`, `dragonflybsd/dports`, `rust-static`, `pytorch-wheels`, `crates.io`, and `mirror-zhiyuan` `gentoo`) settle to `ok`.
  - `keyarchos`: upstream `kos.ieisystem.com:873` refusing connections since Sep 21 (currently ignored). - Fix: set sync interval to 20d
  - Kali: configure and register as a Kali official mirror (<https://www.kali.org/docs/community/setting-up-a-kali-linux-mirror/>).
  - Gentoo: configure official mirror
  - Fedora: investigate mirrormanager issue

- new repos:
  - Nix ecosystem under ('omniflake')
  - Lean4 multiple evaluators, more Formal Verification utilities?

- `monitor-host`:
  - consider those using `mirror-intel`, `rsync-sjtug`, etc., which may throttle in different parts of inbound/outbound between client, mirror server, and S3 storage.

- `sisyphus`:
  - Bare command `sisyphus` should not complain "missing `-c <config>`", we may need to optimize UX.

- `caddy-waf` v2 rewrite, `ban-dream`, and `cerberus` integration:
  - Rewrite `caddy-waf` from scratch as a fresh Go v2 module (`github.com/sjtug/caddy-waf/v2`, dropping the `fabriziosalmi/caddy-waf` replace shim) uniting the lean request-only `waf` engine, BanDream MMDB lookup, and migrated `bandwidth_quota` onto a single shared Caddy App with hot-reloadable IP lists, zero `ResponseWriter` wrapping on `waf` (restoring `sendfile`), native Prometheus metrics, and decision-only event logging.
  - Migrate WAF rules from legacy `crawler-policy.json` / `general-policy.json` to a cleaner request-rule schema (YAML/JSON).
  - Deploy BanDream MMDB sync (`ban-dream-mmdb.{service,timer}`) across `mirror-siyuan`, `mirror-zhiyuan`, and `mirror-ftp`, starting in `monitor` (shadow-log) mode before switching to `enforce`.
  - `mirror-ftp`: provision the same NJU mTLS credentials (`/etc/mirrorz/vector/tls`), enable central `mirrorz-log` Vector forwarding (`requireCentralForwarding = true`), and enable `ban-dream-mmdb.{service,timer}`.
  - `cerberus` ladder challenge difficulty (follow-up requiring `sjtug/cerberus` source changes): `cerberus` currently supports only a single global `difficulty`. Add per-route or request-var-driven difficulty support in `sjtug/cerberus` so selected BanDream `mirrorz.*` reason prefixes and/or `bandwidth_quota` ladder tiers can map to stepped PoW challenge difficulties via Caddyfile `vars` matchers.

- `mirror-intel`/`rsync-gateway`: observability for download bytes (may be hard to estimate in case of redir), etc.

---

- (ignore, and leave this for the user to handle) Add `mirror.sjtu.edu.cn` AAAA record `2001:da8:8000:7100::322:a`
