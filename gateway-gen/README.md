# gateway-gen

The build-time `rsync-gateway.toml` generator for `rsync-sjtug`.

`gateway-gen` reads a Nix-composed JSON `--spec` referencing shared templates (`sisyphus/templates.kdl`), a host's canonical Sisyphus KDL catalog (`hosts/mirror-{siyuan,zhiyuan}/config.kdl`), and `default_s3_bucket` via the shared `sisyphus_schema` PyO3 binding, and writes `rsync-gateway.toml` to `-o/--output` (invoked by `nix/modules/mirror-host/rsync-gateway.nix`).

Inspect generated configs locally with:

```sh
nix build .#rsync-gateway-siyuan .#rsync-gateway-zhiyuan
```
