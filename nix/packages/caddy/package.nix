# Caddy built with SJTUG Cerberus and WAF plugins.
{
  lib,
  caddy,
  git,
  gnused,
  nix,
  writeShellApplication,
}:
let
  cerberusVersion = "v0.5.0";
  caddyWafVersion = "v0.4.1-sjtug.4";
in
(caddy.withPlugins {
  plugins = [
    "github.com/sjtug/cerberus@${cerberusVersion}"
    "github.com/fabriziosalmi/caddy-waf=github.com/sjtug/caddy-waf@${caddyWafVersion}"
  ];
  hash = "sha256-pPQ7/O5zGVaq/vMjETxg9z3ql6Lo5oL4QlTrfmWd5aY=";
}).overrideAttrs
  (old: {
    passthru = (old.passthru or { }) // {
      installedPlugins = [
        "github.com/sjtug/cerberus"
        "github.com/sjtug/caddy-waf"
      ];
      updateScript = lib.getExe (writeShellApplication {
        name = "update-caddy";
        runtimeInputs = [
          git
          gnused
          nix
        ];
        text = ''
          cd "$(git rev-parse --show-toplevel)"
          file="nix/packages/caddy/package.nix"

          latest_cerberus=$(git ls-remote --tags --refs --sort=-v:refname https://github.com/sjtug/cerberus.git 'refs/tags/v*' \
            | head -n1 | sed -E 's|.*refs/tags/||')
          latest_waf=$(git ls-remote --tags --refs --sort=-v:refname https://github.com/sjtug/caddy-waf.git 'refs/tags/v*-sjtug.*' \
            | head -n1 | sed -E 's|.*refs/tags/||')

          if [ -z "$latest_cerberus" ] || [ -z "$latest_waf" ]; then
            echo "failed to discover latest Caddy plugin tags" >&2
            exit 1
          fi

          cur_cerberus=$(sed -nE 's/^[[:space:]]*cerberusVersion = "([^"]+)";/\1/p' "$file")
          cur_waf=$(sed -nE 's/^[[:space:]]*caddyWafVersion = "([^"]+)";/\1/p' "$file")

          if [ "$latest_cerberus" = "$cur_cerberus" ] && [ "$latest_waf" = "$cur_waf" ] && [ "''${1:-}" != "--force" ]; then
            echo "caddy plugins are already up to date (cerberus=$cur_cerberus, caddy-waf=$cur_waf)"
            exit 0
          fi

          sed -i -E \
            -e "s|(cerberusVersion = \")[^\"]+(\";)|\1''${latest_cerberus}\2|" \
            -e "s|(caddyWafVersion = \")[^\"]+(\";)|\1''${latest_waf}\2|" \
            -e "s|(hash = \")[^\"]+(\";)|\1${lib.fakeHash}\2|" \
            "$file"

          build_err=$(nix build --no-link .#caddy 2>&1 || true)
          got_hash=$(printf '%s\n' "$build_err" | sed -nE 's/.*got:[[:space:]]*(sha256-[A-Za-z0-9+/=]+).*/\1/p' | head -n1)
          if [ -z "$got_hash" ]; then
            printf '%s\n' "$build_err" >&2
            echo "failed to extract new caddy plugin hash" >&2
            exit 1
          fi

          sed -i -E "s|(hash = \")[^\"]+(\";)|\1''${got_hash}\2|" "$file"
          echo "Updated caddy plugins: cerberus $cur_cerberus -> $latest_cerberus, caddy-waf $cur_waf -> $latest_waf"
        '';
      });
    };
  })
