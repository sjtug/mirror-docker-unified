# Lightweight Rust directory index responder container image (ustclug/yadex).
{
  pkgs,
  lib,
  mirrorPkgs,
  containerLib,
  yadex ? mirrorPkgs.yadex,
  ...
}:
let
  inherit (containerLib)
    buildImage
    foldImageLayers
    nsswitch
    shellRoot
    tmpDirs
    tmpPerms
    ;

  defaultConfig = pkgs.writeText "yadex-default-config.toml" ''
    [network]
    address = "::"
    port = 8880

    [template]
    index_file = "index.html"

    [service]
    limit = 1000
    root = "/srv/mirror"
    security = "path"
    template_index = true
    json_api = false
  '';

  files = pkgs.runCommand "yadex-files" { } ''
    mkdir -p $out/etc/yadex $out/srv/mirror
    cp ${defaultConfig} $out/etc/yadex/config.toml
    cp ${yadex.defaultTemplate} $out/etc/yadex/index.html
  '';

  root = shellRoot [ pkgs.tini ];
in
buildImage {
  name = "sjtug/yadex";
  tag = "latest";
  copyToRoot = [
    root
    files
    nsswitch
    tmpDirs
  ];
  perms = tmpPerms;
  layers = foldImageLayers [
    { deps = [ yadex ]; }
    { deps = [ pkgs.tini ]; }
  ];
  config = {
    Env = [
      "PATH=${
        lib.makeBinPath [
          yadex
          pkgs.tini
        ]
      }:/bin:/usr/bin"
    ];
    Entrypoint = [
      "${pkgs.tini}/bin/tini"
      "-g"
      "--"
      "${lib.getExe yadex}"
    ];
    Cmd = [
      "--config"
      "/etc/yadex/config.toml"
    ];
    WorkingDir = "/srv/mirror";
    ExposedPorts."8880/tcp" = { };
    Volumes."/srv/mirror" = { };
  };
}
