# mirror-intel intelligent cache/redirect service container image.
# Site-specific Rocket.toml and omniflake-whitelist.txt are generated and
# bind-mounted at runtime by `nix/modules/mirror-host/mirror-intel.nix`.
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

  app = pkgs.runCommand "mirror-intel-app" { } ''
    mkdir -p $out/app
    ln -s ${lib.getExe mirrorPkgs.mirror-intel} $out/app/mirror-intel
  '';
in
buildImage {
  name = "sjtug/mirror-intel";
  tag = "latest";
  copyToRoot = [
    app
    caCertificates
    nsswitch
    tmpDirs
  ];
  perms = tmpPerms;
  layers = foldImageLayers [
    { deps = [ mirrorPkgs.mirror-intel ]; }
  ];
  config = {
    Env = sslEnv ++ [ "ROCKET_TOML_PATH=/app/Rocket.toml" ];
    WorkingDir = "/app";
    Cmd = [ "/app/mirror-intel" ];
    ExposedPorts."8000/tcp" = { };
  };
}
