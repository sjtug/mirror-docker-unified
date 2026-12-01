# Shared helpers for nix2container images under `nix/containers/`.
#
# Replaces the per-service Dockerfiles for every image whose contents we can
# express in Nix. Build & load into Docker with:
#
#   nix run .#image-<name>.copyToDockerDaemon
#
# (see the `nix-images` Makefile target). The frontend image is built by its
# own flake (`inputs.frontend`).
{
  pkgs,
  lib,
  nix2container,
}:
let
  ### Layering helper (same pattern as frontend/docker.nix) ###
  # Nest all layers so that prior layers are dependencies of later layers.
  # This way, we should avoid redundant dependencies.
  foldImageLayers =
    let
      mergeToLayer =
        priorLayers: component:
        assert builtins.isList priorLayers;
        assert builtins.isAttrs component;
        let
          layer = nix2container.buildLayer (component // { layers = priorLayers; });
        in
        priorLayers ++ [ layer ];
    in
    layers: lib.foldl mergeToLayer [ ] layers;

  # /bin with bash, coreutils and friends; /usr/bin/env; /bin/sh.
  shellRoot =
    extra:
    pkgs.buildEnv {
      name = "shell-root";
      paths = [
        pkgs.bashInteractive
        pkgs.coreutils
      ]
      ++ extra;
      pathsToLink = [ "/bin" ];
      postBuild = ''
        ln -sfn bash $out/bin/sh
        mkdir -p $out/usr/bin
        ln -s ../../bin/env $out/usr/bin/env
      '';
    };

  # World-writable /tmp. Kept as its own copyToRoot entry with only /tmp in
  # it: perms are attached per source store path, and nix2container refuses
  # to merge a directory (e.g. /var) that appears both with and without
  # perms, so this derivation must not overlap with fakeNss & friends.
  # Other runtime dirs (/run, ...) are created at container runtime on the
  # writable overlay (see git-backend/cmd.sh).
  tmpDirs = pkgs.runCommand "tmp-dirs" { } ''
    mkdir -p $out/tmp
  '';

  tmpPerms = [
    {
      path = tmpDirs;
      regex = "";
      mode = "1777";
    }
  ];

  nsswitch = pkgs.runCommand "nsswitch" { } ''
    mkdir -p $out/etc
    echo "hosts: files dns" > $out/etc/nsswitch.conf
  '';

  caCertificates = pkgs.dockerTools.caCertificates;

  sslEnv = [
    "SSL_CERT_FILE=/etc/ssl/certs/ca-bundle.crt"
    "NIX_SSL_CERT_FILE=/etc/ssl/certs/ca-bundle.crt"
  ];

  buildImage = nix2container.buildImage;
in
{
  inherit
    foldImageLayers
    shellRoot
    tmpDirs
    tmpPerms
    nsswitch
    caCertificates
    sslEnv
    buildImage
    ;
}
