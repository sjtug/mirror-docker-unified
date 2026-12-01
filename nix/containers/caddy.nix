# Caddy edge reverse-proxy / static-file server container image.
{
  pkgs,
  lib,
  mirrorPkgs,
  containerLib,
  caddy ? mirrorPkgs.caddy,
  ...
}:
let
  inherit (containerLib)
    buildImage
    caCertificates
    foldImageLayers
    nsswitch
    shellRoot
    sslEnv
    tmpDirs
    tmpPerms
    ;

  root = shellRoot [ pkgs.curl ]; # curl: compose healthcheck
in
buildImage {
  name = "sjtug/caddy";
  tag = "latest";
  copyToRoot = [
    root
    caCertificates
    nsswitch
    tmpDirs
  ];
  perms = tmpPerms;
  # Isolate the big, stable dependencies into nested layers so image
  # rebuilds only re-push the thin root layer.
  layers = foldImageLayers [
    { deps = [ caddy ]; }
    { deps = [ pkgs.curl ]; }
  ];
  config = {
    Env = sslEnv ++ [
      "PATH=${lib.makeBinPath [ caddy ]}:/bin:/usr/bin"
      "XDG_CONFIG_HOME=/config"
      "XDG_DATA_HOME=/data"
    ];
    WorkingDir = "/srv";
    Cmd = [ "caddy" ];
    ExposedPorts = {
      "80/tcp" = { };
      "443/tcp" = { };
    };
  };
}
