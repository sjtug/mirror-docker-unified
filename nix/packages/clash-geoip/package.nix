# MaxMind GeoIP country database for clash/mihomo (pinned release).
{
  lib,
  fetchurl,
  gawk,
  git,
  gnused,
  nix,
  writeShellApplication,
}:
let
  version = "20260812";
in
fetchurl {
  url = "https://github.com/Dreamacro/maxmind-geoip/releases/download/${version}/Country.mmdb";
  hash = "sha256-tqUl2P/XYotZoceFMmSTeuOiNjLe6+2dquLr/7+HYmU=";

  passthru = {
    inherit version;
    updateScript = lib.getExe (writeShellApplication {
      name = "update-clash-geoip";
      runtimeInputs = [
        gawk
        git
        gnused
        nix
      ];
      text = ''
        cd "$(git rev-parse --show-toplevel)"
        latest=$(git ls-remote --tags --refs --sort=-v:refname https://github.com/Dreamacro/maxmind-geoip.git \
          | awk '{sub("refs/tags/", "", $2); if ($2 ~ /^[0-9]{8}$/) { print $2; exit }}')
        if [ -z "$latest" ]; then
          echo "failed to discover latest maxmind-geoip release tag" >&2
          exit 1
        fi

        file="nix/packages/clash-geoip/package.nix"
        current=$(sed -nE 's/^[[:space:]]*version = "([^"]+)";/\1/p' "$file")
        if [ "$latest" = "$current" ]; then
          echo "clash-geoip is already up to date ($current)"
          exit 0
        fi

        url="https://github.com/Dreamacro/maxmind-geoip/releases/download/''${latest}/Country.mmdb"
        raw_hash=$(nix-prefetch-url --type sha256 "$url")
        sri_hash=$(nix hash convert --hash-algo sha256 --to sri "$raw_hash")

        sed -i -E \
          -e "s|(version = \")[^\"]+(\";)|\1''${latest}\2|" \
          -e "s|(hash = \")[^\"]+(\";)|\1''${sri_hash}\2|" \
          "$file"
        echo "Updated clash-geoip: $current -> $latest"
      '';
    });
  };
}
