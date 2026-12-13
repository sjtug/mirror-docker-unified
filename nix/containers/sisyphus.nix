# Sisyphus sync worker container image.
#
# NOTE: Julia + StorageMirrorServer.jl are intentionally dropped — the only
# worker using them (zhiyuan `julia`) has been commented out in
# config.zhiyuan.toml for a long time, and Pkg installation is impure.
# Re-add via a julia environment derivation if that worker is revived.
{
  pkgs,
  lib,
  nixLib,
  mirrorPkgs,
  containerLib,
  python ? pkgs.python3,
  ...
}:
let
  inherit (nixLib) relativeToRoot;
  inherit (containerLib)
    buildImage
    caCertificates
    foldImageLayers
    shellRoot
    sslEnv
    tmpDirs
    tmpPerms
    ;

  pythonEnv = python.withPackages (ps: [
    ps.python-dateutil
    mirrorPkgs.sisyphus-schema-python
  ]);
  workerTools = [
    pkgs.rsync
    pkgs.wget
    pkgs.gitMinimal
    pkgs.jq
    pkgs.curl
    pkgs.unzip
    pkgs.openssl
    pkgs.openssh
    pkgs.gnutar
    pkgs.gzip
    pkgs.bzip2
    pkgs.xz
    pkgs.gnused
    pkgs.gnugrep
    pkgs.gawk
    pkgs.findutils
    pkgs.diffutils
    pkgs.util-linux # flock
    pkgs.hostname
    pkgs.ostree
    pkgs.diskus
    mirrorPkgs.apt-mirror
    mirrorPkgs.genisolist
  ];
  app = pkgs.runCommand "sisyphus-app" { } ''
    mkdir -p $out/app/v2 $out/app/rsync_sjtug $out/root/.ssh
    ln -s ${lib.getExe mirrorPkgs.sisyphus} $out/app/sisyphus
    ln -s ${lib.getExe mirrorPkgs.mirror-clone} $out/app/v2/mirror-clone
    ln -s ${mirrorPkgs.genisolist}/share/genisolist $out/app/genisolist
    for f in ${mirrorPkgs.rsync-sjtug}/bin/*; do
      ln -s "$f" $out/app/rsync_sjtug/
    done
    # ftpsync needs a writable etc/ (ftpsync.sh renders ftpsync.conf there),
    # so copy instead of symlinking; perms below make it writable.
    cp -r ${mirrorPkgs.archvsync} $out/app/archvsync
    chmod -R u+w $out/app/archvsync

    # Reviewed SSH host keys and config for SSH rsync transport.
    cp ${relativeToRoot "sisyphus/known_hosts"} $out/root/.ssh/known_hosts
    cp ${relativeToRoot "sisyphus/ssh_config"} $out/root/.ssh/config

    # Read-only git credential helper mounted from the relocatable mirror-workers bundle.
    cat > $out/root/.gitconfig <<'EOF'
    [credential]
    	helper = /opt/mirror-workers/bin/git-credential-helper
    EOF
  '';
  root = shellRoot workerTools;
in
buildImage {
  name = "sjtug/sisyphus";
  tag = "latest";
  copyToRoot = [
    root
    app
    pkgs.dockerTools.fakeNss # includes /etc/nsswitch.conf
    caCertificates
    tmpDirs
  ];
  # perms regexes are matched against the *source* store path, hence the
  # unanchored patterns scoped to the `app` derivation.
  perms = tmpPerms ++ [
    {
      path = app;
      regex = "/app/archvsync";
      mode = "0777";
    }
    {
      path = app;
      regex = "/root";
      mode = "0700";
    }
  ];
  # awscli2 and python bring in the heaviest closures; isolate them (and
  # the other stable tool sets) so routine image rebuilds stay cheap.
  layers = foldImageLayers [
    { deps = [ pkgs.awscli2 ]; }
    { deps = [ pythonEnv ]; }
    { deps = workerTools; }
    {
      deps = [
        mirrorPkgs.sisyphus
        mirrorPkgs.mirror-clone
        mirrorPkgs.rsync-sjtug
        mirrorPkgs.archvsync
      ];
    }
  ];
  config = {
    Env = sslEnv ++ [
      "PATH=${
        lib.makeBinPath [
          pkgs.awscli2
          pythonEnv
        ]
      }:/bin:/usr/bin"
      "HOME=/root"
      "GIT_SSL_CAINFO=/etc/ssl/certs/ca-bundle.crt"
    ];
    WorkingDir = "/app";
    Entrypoint = [ "/app/sisyphus" ];
    ExposedPorts = {
      "8081/tcp" = { };
      "7001/tcp" = { };
    };
  };
}
