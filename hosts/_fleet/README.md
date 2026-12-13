# Fleet

Register hosts in `inventory.nix`. Each name is an SSH alias and a directory under `hosts/` with `default.nix`. Mirrors also need `config.kdl`.

- `mirror.nix`: shared mirror defaults.
- `full-mirror.nix`: adds cross-site catalogs and worker S3/PostgreSQL mounts.
- `monitoring.nix`: monitoring defaults.
- `sops.nix` and `*-secrets.nix`: runtime files for each role.

Keep host-specific settings in `hosts/<name>/default.nix`.
