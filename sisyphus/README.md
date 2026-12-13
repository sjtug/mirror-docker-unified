# Sisyphus Templates & `mirror-workers`

Shared Sisyphus v0.1.0 KDL v2.0.0 templates, relocatable sync worker scripts, and SSH transport defaults for all SJTUG mirror hosts (`mirror-siyuan`, `mirror-zhiyuan`, `mirror-ftp`).

## Layout

```text
sisyphus/
├── templates.kdl          # Shared fleet (sync, serve, mirrorz) composition templates
├── known_hosts            # Reviewed upstream SSH host keys (mounted into /root/.ssh)
├── ssh_config             # Container SSH transport defaults
└── workers/               # Packaged by nix/packages/mirror-workers -> /opt/mirror-workers:ro
    ├── bin/               # Executable sync workers (relocatable, bash -n & shellcheck checked)
    ├── lib/               # Shared bash helpers (common.bash, rsync.bash, git.bash)
    ├── python/            # Shared mirror_workers Python package (crates_index, omniflake, ostree, mirrorz)
    ├── share/             # Static worker data (conda specs, rsync filters, mirrorz metadata, omniflake)
    └── tests/             # Unit tests executed by `nix flake check` (`sisyphus-worker-tests`)
```

> `workers/` is mounted read-only at `/opt/mirror-workers:ro` via `mirror.sisyphus.workerPackage`, so editing worker scripts or `templates.kdl` never rebuilds the `image-sisyphus` OCI image.

## Pre-Defined Fleet Templates ([`templates.kdl`](templates.kdl))

`defaults` sets `sync max-attempts=5 retry-interval="1min"` for all executable repos.

| Template         | `extends` | Params (required / `[default]`)                  | Worker & Default `serve`                                                                           |
| ---------------- | --------- | ------------------------------------------------ | -------------------------------------------------------------------------------------------------- |
| `rsync`          | —         | `interval`, `source`                             | `bin/rsync` → `/srv/mirror/{name}`, `timeout="6h"`, `serve default`                                |
| `rsync-s3`       | —         | `interval`, `source`                             | `bin/rsync-fetcher` (`keep=1 partial=2`, `timeout="4h"`), `serve rsync-gateway`                    |
| `clone-s3`       | —         | `interval`, `[prefix="{name}"]`                  | `bin/mirror-clone` (`--target-type s3 --s3-prefix {prefix}`, `timeout="4h"`), `serve mirror-intel` |
| `git`            | —         | `interval`, `source`                             | `bin/git-mirror` → `/srv/mirror/{name}`, `timeout="2h"`, `serve git`                               |
| `lean-git`       | `git`     | _(inherited)_                                    | Overrides `sync path="/srv/mirror/{name}.git"`                                                     |
| `git-worktree`   | —         | `interval`, `source`                             | `bin/git-worktree` → `/srv/mirror/{name}`, `timeout="2h"`, `serve git`                             |
| `github-release` | —         | `upstream`, `[interval="1d"]`, `[retain=5]`      | `bin/github-release --retain {retain}`, `serve redir-force`                                        |
| `redir`          | —         | `target`                                         | `sync external`, `serve redir target="{target}"`                                                   |
| `ftp-redir`      | `redir`   | `[target="{{scheme}}://ftp.sjtu.edu.cn/{name}"]` | Redirects to `ftp.sjtu.edu.cn/{name}`                                                              |
| `mirror-intel`   | —         | —                                                | `sync external`, `serve mirror-intel`                                                              |
| `static`         | —         | —                                                | `sync external`, `serve default path="/srv/mirror/{name}"`                                         |
| `mirrorz`        | —         | —                                                | `bin/mirrorz` (`5min`, `max-attempts=2`, `retry-interval="15s"`), `serve ignore unified="disable"` |

Host-specific S3 endpoint, unified `"jCloud S3"` region, bucket, Postgres DSN, staging dir, and proxy URLs are injected by Nix (`nix/modules/mirror-host/sisyphus.nix`) as `MIRROR_*` environment variables and never hardcoded in `templates.kdl` or host catalogs.

## Extending & Authoring New Repo Templates

### Where to define new templates

- **Shared across hosts**: add `template "<name>"` to [`sisyphus/templates.kdl`](templates.kdl).
- **Host-specific**: declare `template "<name>"` directly inside `hosts/mirror-<host>/config.kdl`. All `-c` files are merged before any template or repo resolves, so host-local templates may `extends` shared templates from `templates.kdl`.
- Duplicate template names across loaded files fail validation.

### Writing a new template

```kdl
// 1. Standalone template with required and defaulted parameters
template "two-stage-apt" {
    param "interval"
    param "source"
    param "timeout" default="6h"

    sync script="/opt/mirror-workers/bin/ubuntu-debian-rsync" \
         interval="{interval}" source="{source}" path="/srv/mirror/{name}" timeout="{timeout}"
    serve default no-redir-http=#true
}

// 2. Specializing an existing template via single-parent `extends`
//    (chains may be multiple levels deep; cycles are rejected)
template "ftp-rsync" extends="rsync" {
    param "subdir"                  // add a required parameter
    param "interval" default="6h"   // supply or override a default on an inherited parameter

    sync path="/srv/mirror/pub/{subdir}" {
        append-args "--delay-updates" "--delete-excluded"
    }
    serve path="/srv/mirror/{name}" no-redir-http=#true
}
```

### Instantiating & overriding in a host catalog

```kdl
(ftp-rsync)repo "debian" source="rsync://ftp.debian.org/debian/" subdir=".mirror1/ftp.debian.org/debian" {
    sync {
        append-args "-6"            // appends after template's args
        env ignore_vanish=#true     // merges into template's env
    }
}

// Clear an inherited optional field or env key with `#null`:
(rsync-s3)repo "example" interval="6h" source="rsync://example.org/repo/" {
    sync {
        args                        // empty `args` clears inherited args to []
        env partial=#null           // deletes inherited `partial` env key
    }
}

// Pause sync while keeping Caddy serving:
(rsync)repo "paused-repo" interval="6h" source="rsync://example.org/p/" {
    sync enabled=#false
}

// Comment out a repo completely with KDL v2 slashdash:
/- (rsync)repo "temporarily-offline" interval="6h" source="rsync://example.org/off/"
```

### Resolution & Placeholder Rules

1. **Layer merge order**: `defaults` → root template → child template(s) → `repo` overrides.
2. **Placeholders**:
   - `{name}` is always available in template strings and `param` defaults; use `{{` / `}}` for literal braces (e.g. Caddy `{scheme}`).
   - `{<param>}` is substituted non-recursively during template expansion (caller-supplied values are never re-expanded).
   - `{source}` and `{path}` are expanded post-merge inside `sync.args` and `sync.append-args`.
3. **Lists & maps**:
   - `args` **replaces** inherited `args`; `append-args` **appends** in layer order.
   - `env` **merges by key** (`#true` → `"1"`, `#false` → `"0"`, `#null` deletes key). Only `SISYPHUS_<key>` is exported to workers.
   - `serve` without a positional `<mode>` inherits the template's serve mode.
4. **Adding a new worker script**:
   - Place an executable (`chmod 0755`, `#!/usr/bin/env bash` or `#!/usr/bin/env python3`) under `sisyphus/workers/bin/<worker>`.
   - Reuse `lib/common.bash` (`load_dotenv_file`, `apply_*_proxy`), `lib/rsync.bash`, `lib/git.bash`, or `python/mirror_workers/`.
   - Reference it in a template or repo as `script="/opt/mirror-workers/bin/<worker>"`.

## Editor Support (`sisyphus-lsp`)

`nix develop` provides both `sisyphus` and `sisyphus-lsp` on `PATH` (once `sisyphus-src` points at `v0.1.0+`). `sisyphus-lsp` automatically discovers `sisyphus/templates.kdl` when editing any `hosts/mirror-*/config.kdl` and supplies:

- **Inlay hints**: defaulted template params (`interval="1d" retain=5`, `prefix="..."`), inherited timeouts, resolved serve targets/paths (`→ {scheme}://ftp.sjtu.edu.cn/...`, `/srv/mirror/...`), and template `extends` inheritance.
- **Hover & go-to-definition**: inspect resolved repo configs or template chains; jump from `(template)` → `sisyphus/templates.kdl`, `extends`, `mirrorz link-to`, and `/opt/mirror-workers/...` scripts.
- **Live diagnostics, completions & outline symbols**: updates open host catalogs live as `templates.kdl` is edited.

Configure your editor to attach `sisyphus-lsp` to `*.kdl` files (e.g. Neovim `vim.lsp.config("sisyphus_lsp", { cmd = { "sisyphus-lsp" }, filetypes = { "kdl" }, root_markers = { "sisyphus/templates.kdl", ".git" } })` or Helix `[language-server.sisyphus-lsp] command = "sisyphus-lsp"`).

## Validation Commands

```sh
# Validate a host catalog against shared templates
sisyphus config check -c sisyphus/templates.kdl -c hosts/mirror-siyuan/config.kdl

# Inspect resolved JSON for a catalog (or dry-run a single worker's argv & env)
sisyphus config show -c sisyphus/templates.kdl -c hosts/mirror-zhiyuan/config.kdl
sisyphus exec --dry-run -c sisyphus/templates.kdl -c hosts/mirror-siyuan/config.kdl alpine

# Build the worker bundle (runs bash -n and shellcheck) and run worker + catalog checks
nix build .#mirror-workers
nix build .#checks.x86_64-linux.sisyphus-worker-tests
```
