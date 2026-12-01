# Clash / mihomo proxy container image.
#
# Replaces clash/Dockerfile (dreamacro/clash base + runtime-downloaded
# Country.mmdb). Upstream clash is discontinued; mihomo (clash-meta) is the
# maintained, config-compatible successor packaged in nixpkgs.
{
  pkgs,
  lib,
  mirrorPkgs,
  containerLib,
  ...
}:
let
  inherit (containerLib)
    buildImage
    caCertificates
    foldImageLayers
    nsswitch
    sslEnv
    tmpDirs
    tmpPerms
    ;

  etcClash = pkgs.runCommand "clash-etc" { } ''
    mkdir -p $out/etc/clash
    ln -s ${mirrorPkgs.clash-geoip} $out/etc/clash/Country.mmdb
  '';
in
buildImage {
  name = "sjtug/clash";
  tag = "latest";
  copyToRoot = [
    etcClash
    caCertificates
    nsswitch
    tmpDirs
  ];
  perms = tmpPerms;
  layers = foldImageLayers [
    { deps = [ pkgs.mihomo ]; }
    { deps = [ mirrorPkgs.clash-geoip ]; }
  ];
  config = {
    Env = sslEnv;
    Entrypoint = [ (lib.getExe pkgs.mihomo) ];
    Cmd = [
      "-d"
      "/etc/clash"
    ];
    ExposedPorts = {
      "8080/tcp" = { };
      "1080/tcp" = { };
    };
  };
}
