# Per-system packages, nix2container images, generated site artifacts, and
# per-site frontend images.
{
  self,
  nixLib,
  fleet,
  mkMirrorHostArgs,
  ...
}:
{
  perSystem =
    {
      pkgs,
      lib,
      system,
      inputs',
      sisyphusTooling,
      ...
    }:
    let
      inherit (sisyphusTooling)
        sisyphusSchemaPython
        mirrorPkgs
        python
        virtualenv-dev
        ;

      containerLib = import (nixLib.relativeToRoot "nix/containers/_lib.nix") {
        inherit pkgs lib;
        nix2container = inputs'.nix2container.packages.nix2container;
      };

      containerArgs = {
        inherit
          pkgs
          lib
          nixLib
          mirrorPkgs
          python
          containerLib
          ;
      };

      containerImages = lib.mergeAttrsList (
        map (
          path:
          let
            name = lib.removeSuffix ".nix" (builtins.baseNameOf (toString path));
          in
          {
            "image-${name}" = import path containerArgs;
          }
        ) (nixLib.scanPaths (nixLib.relativeToRoot "nix/containers"))
      );

      generatedSiteArtifacts = lib.optionalAttrs (system == "x86_64-linux") (
        let
          mirrorConfigs = lib.filterAttrs (_: sc: sc.config.mirror.enable or false) self.systemConfigs;
          pickFile =
            name: path:
            pkgs.runCommand name { } ''
              cp ${path} "$out"
            '';
        in
        lib.concatMapAttrs (
          _: sc:
          let
            m = sc.config.mirror;
            inherit (m) site;
          in
          {
            "caddyfile-${site}" = pickFile "Caddyfile.${site}" m.caddy.generated.caddyfile;
            "repositories-${site}" = pickFile "repositories.${site}.csv" m.caddy.generated.repositoriesCsv;
            "local-repositories-${site}" =
              pickFile "local-repositories.${site}.txt" m.caddy.generated.localRepositoriesTxt;
          }
          // lib.optionalAttrs m.rsyncGateway.enable {
            "rsync-gateway-${site}" = m.rsyncGateway.generatedConfig;
          }
        ) mirrorConfigs
      );

      # Built by the frontend flake's own docker.nix (nix2container).
      # Astro/Vite inlines PUBLIC_SITE_NAME, so each full mirror needs its own image.
      frontendImages =
        let
          frontendPackages = inputs'.frontend.packages;
          frontendFor =
            site:
            frontendPackages.frontend.overrideAttrs (old: {
              env = (old.env or { }) // {
                PUBLIC_SITE_NAME = site;
              };
            });
          frontendImageFor =
            site:
            frontendPackages.docker-image.override {
              frontend = frontendFor site;
              inherit site;
            };
        in
        lib.mapAttrs' (
          _: h:
          lib.nameValuePair "image-frontend-${h.site}" (frontendImageFor (lib.strings.toSentenceCase h.site))
        ) fleet.fullMirrors;
      # Base packages + container images needed by systemConfigs, exposed via
      # perSystem `_module.args` so `nix/flake/hosts.nix` never reads back into
      # `self.packages` (which also includes `generatedSiteArtifacts` from
      # `self.systemConfigs`).
      basePackages = {
        inherit virtualenv-dev;

        inherit (mirrorPkgs)
          caddy
          go-queue
          multiwatch
          sisyphus
          mirror-clone
          mirror-intel
          rsync-sjtug
          archvsync
          apt-mirror
          caddy-gen
          clash-geoip
          gateway-gen
          genisolist
          mirror-repo-size-collector
          mirror-workers
          omniflake-whitelist
          rotate-gitlab-credentials
          validate-ban-dream-mmdb
          yadex
          ;
      }
      // containerImages
      // lib.optionalAttrs (sisyphusSchemaPython != null) {
        sisyphus-schema-python = sisyphusSchemaPython;
      }
      // lib.optionalAttrs ((mirrorPkgs.sisyphus-lsp or null) != null) {
        sisyphus-lsp = mirrorPkgs.sisyphus-lsp;
      }
      // frontendImages;
    in
    {
      _module.args.mirrorHostArgs = mkMirrorHostArgs basePackages;

      packages = basePackages // generatedSiteArtifacts;
    };
}
