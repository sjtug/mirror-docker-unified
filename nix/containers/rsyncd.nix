# rsyncd daemon container image.
{
  pkgs,
  containerLib,
  ...
}:
let
  inherit (containerLib)
    buildImage
    foldImageLayers
    shellRoot
    tmpDirs
    tmpPerms
    ;

  root = shellRoot [ pkgs.rsync ];

  # rsyncd opens `/var/run/rsyncd.lock` when `max connections` is set.
  # Point `/var/run` at `/run` (which the container runtime mounts writable)
  # without attaching custom perms so nix2container merges `/var` cleanly with
  # `fakeNss` (`/var/empty`).
  varRun = pkgs.runCommand "rsyncd-var-run" { } ''
    mkdir -p "$out/var"
    ln -s /run "$out/var/run"
  '';
  # rsyncd drops privileges to uid=nobody, gid=nogroup by default; nixpkgs'
  # fakeNss provides `nobody` (65534) but omits `nogroup`.
  nss = pkgs.dockerTools.fakeNss.override {
    extraGroupLines = [ "nogroup:x:65534:" ];
  };
in
buildImage {
  name = "sjtug/rsyncd";
  tag = "latest";
  copyToRoot = [
    root
    nss
    tmpDirs
    varRun
  ];
  perms = tmpPerms;
  layers = foldImageLayers [
    { deps = [ pkgs.rsync ]; }
  ];
  config = {
    Env = [ "PATH=/bin:/usr/bin" ];
    WorkingDir = "/app";
    Cmd = [
      "rsync"
      "--daemon"
      "--no-detach"
    ];
    ExposedPorts."873/tcp" = { };
  };
}
