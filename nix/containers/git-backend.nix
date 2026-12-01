# Git smart-HTTP backend container image (nginx + fcgiwrap + git-http-backend + go-queue).
{
  pkgs,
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
    shellRoot
    tmpDirs
    tmpPerms
    ;

  # Runtime environment for nginx + git-http-backend + the pack queue
  # (formerly nix/git-backend-runtime.nix). Everything the container's
  # scripts expect under /runtime/{bin,sbin,conf}.
  gitBackendRuntime = pkgs.buildEnv {
    name = "git-backend-runtime";
    paths = [
      pkgs.fcgiwrap
      pkgs.gitMinimal
      mirrorPkgs.go-queue
      mirrorPkgs.multiwatch
      pkgs.nginx
      pkgs.spawn_fcgi
      pkgs.tini
    ];
  };
  files = pkgs.runCommand "git-backend-files" { } ''
    mkdir -p $out/etc/nginx $out/www/empty $out/www/git-guide
    ln -s ${gitBackendRuntime} $out/runtime
    cp ${relativeToRoot "git-backend/nginx.conf"} $out/etc/nginx/nginx.conf
    cp ${relativeToRoot "git-backend/index.html"} $out/www/git-guide/index.html
    cp ${relativeToRoot "git-backend/gitconfig"} $out/etc/gitconfig
    install -m 0755 ${relativeToRoot "git-backend/cmd.sh"} $out/cmd.sh
    install -m 0755 ${relativeToRoot "git-backend/queue-wrapper.sh"} $out/queue-wrapper.sh

    # Validate nginx configuration syntax (including PCRE2 regexes) at build time.
    sed \
      -e '/^user root;/d' \
      -e 's|listen[[:space:]]*\*:80;|listen 127.0.0.1:18080;|' \
      -e "s|/run/|$TMPDIR/|g" \
      -e "s|/runtime/conf/|${pkgs.nginx}/conf/|g" \
      "$out/etc/nginx/nginx.conf" > "$TMPDIR/nginx-check.conf"
    ${pkgs.nginx}/bin/nginx -t -p "$TMPDIR" -e stderr -c "$TMPDIR/nginx-check.conf"
  '';
  root = shellRoot [ ];
in
buildImage {
  name = "sjtug/git-backend";
  tag = "latest";
  copyToRoot = [
    root
    files
    pkgs.dockerTools.fakeNss
    caCertificates
    tmpDirs
  ];
  perms = tmpPerms;
  layers = foldImageLayers [
    { deps = [ gitBackendRuntime ]; }
  ];
  config = {
    Env = [ "PATH=/runtime/bin:/runtime/sbin:/bin:/usr/bin" ];
    Entrypoint = [
      "/runtime/bin/tini"
      "-g"
      "--"
    ];
    Cmd = [ "/cmd.sh" ];
    WorkingDir = "/srv";
    ExposedPorts."80/tcp" = { };
    Volumes."/git" = { };
  };
}
