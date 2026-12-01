# mirror-intel intelligent cache/redirect service container image.
{
  pkgs,
  lib,
  nixLib,
  mirrorPkgs,
  containerLib,
  ...
}:
let
  inherit (nixLib) relativeToRoot;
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
    cp ${relativeToRoot "mirror-intel/Rocket.toml"} $out/app/Rocket.toml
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
