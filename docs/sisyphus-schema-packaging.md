# Packaging the `sisyphus_schema` Python Binding (`sisyphus-schema-python`)

`mirror-docker-unified` packages the PyO3 extension crate `crates/sisyphus-schema-python` from the `sisyphus` Cargo workspace via [`nix/packages/sisyphus-schema-python/package.nix`](../nix/packages/sisyphus-schema-python/package.nix) using `python3Packages.buildPythonPackage`, `rustPlatform.importCargoLock`, and `rustPlatform.maturinBuildHook`.

## Default Behavior

- `sisyphus-schema-python` reuses the shared pinned `sisyphus.src` (from the `sisyphus-src` flake input) defined in [`nix/packages/sisyphus/package.nix`](../nix/packages/sisyphus/package.nix).
- It is built and wired automatically into:
  - `packages.<system>.sisyphus-schema-python`
  - `packages.<system>.caddy-gen` (runs `repos_test.py` and `config_loader_test.py` in `pytestCheckPhase`)
  - `packages.<system>.gateway-gen` (runs `gateway_gen_test.py` in `pytestCheckPhase`)
  - `packages.<system>.virtualenv-dev` (via `pyproject-nix.build.hacks.nixpkgsPrebuilt`)
  - `packages.<system>.image-sisyphus` (for `mirrorz.py` inside sync worker containers)

## Overriding `sisyphusSrc` Locally (Sibling Checkout)

When developing `sisyphus` in a sibling checkout (e.g. `../sisyphus`) before tagging a new release, use `flake.lib.withSisyphusSrc` to build the daemon, schema binding, and wired Python packages without editing `flake.lock` or hardcoding paths.

Local path sources passed to `withSisyphusSrc` are automatically filtered with `lib.cleanSourceWith` to exclude `target/`, `.git/`, `.direnv/`, `.venv/`, `__pycache__/`, and `result*`.

### Build `sisyphus`, `sisyphus-schema-python`, `caddy-gen`, `gateway-gen`, and `virtualenv-dev`

```sh
# From the mirror-docker-unified root (requires --impure for local sibling path ../sisyphus):
SISYPHUS_SRC="$(realpath ../sisyphus)"

nix build --impure --no-link --expr "
  let
    p = ((builtins.getFlake \"git+file://$PWD\").lib.withSisyphusSrc $SISYPHUS_SRC)
          .packages.\${builtins.currentSystem};
  in [ p.sisyphus p.sisyphus-schema-python p.caddy-gen p.gateway-gen p.virtualenv-dev ]
"
```

> **Untracked local files:** `git+file://` flakes ignore untracked files. If you are testing uncommitted Nix files before `git add`, evaluate against `path:$PWD` instead of `git+file://$PWD`.

### Verify `import sisyphus_schema` in `virtualenv-dev`

```sh
SISYPHUS_SRC="$(realpath ../sisyphus)"
VENV=$(nix build --impure --no-link --print-out-paths --expr "
  ((builtins.getFlake \"git+file://$PWD\").lib.withSisyphusSrc $SISYPHUS_SRC)
    .packages.\${builtins.currentSystem}.virtualenv-dev
")

"$VENV/bin/python3" -c 'import sisyphus_schema; print(sisyphus_schema.__file__, dir(sisyphus_schema))'
```
