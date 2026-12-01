# gateway-gen

The `rsync-gateway.toml` generator for `rsync-sjtug`.

`gateway-gen` reads the canonical Sisyphus TOML configuration (`hosts/mirror-{siyuan,zhiyuan}/config.toml`) via the shared `sisyphus_schema` PyO3 binding and generates the corresponding `rsync-gateway.toml` endpoints.
