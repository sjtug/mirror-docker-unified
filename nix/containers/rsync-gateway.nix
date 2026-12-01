# rsync-gateway S3-backed HTTP/rsync gateway container image.
{
  pkgs,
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

  app = pkgs.runCommand "rsync-gateway-app" { } ''
    mkdir -p $out/app
    for f in ${mirrorPkgs.rsync-sjtug}/bin/*; do
      ln -s "$f" $out/app/
    done
  '';
in
buildImage {
  name = "sjtug/rsync-gateway";
  tag = "latest";
  copyToRoot = [
    app
    caCertificates
    nsswitch
    tmpDirs
  ];
  perms = tmpPerms;
  layers = foldImageLayers [
    { deps = [ mirrorPkgs.rsync-sjtug ]; }
  ];
  config = {
    Env = sslEnv;
    WorkingDir = "/app";
    Cmd = [ "/app/rsync-gateway" ];
    ExposedPorts."8000/tcp" = { };
  };
}
