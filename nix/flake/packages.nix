# Per-system packages, nix2container images, generated site artifacts, and
# per-site frontend images.
{
  self,
  inputs,
  nixLib,
  ...
}:
{
  perSystem =
    {
      pkgs,
      lib,
      system,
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

      containerLib = import ../containers/_lib.nix {
        inherit pkgs lib;
        nix2container = inputs.nix2container.packages.${system}.nix2container;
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
        ) (nixLib.scanPaths ../containers)
      );

      generatedSiteArtifacts = lib.optionalAttrs (system == "x86_64-linux") (
        let
          siyuanCfg = self.systemConfigs.mirror-siyuan.config.mirror;
          zhiyuanCfg = self.systemConfigs.mirror-zhiyuan.config.mirror;
          ftpCfg = self.systemConfigs.mirror-ftp.config.mirror;
          pickFile =
            name: path:
            pkgs.runCommand name { } ''
              cp ${path} "$out"
            '';
        in
        {
          caddyfile-siyuan = pickFile "Caddyfile.siyuan" siyuanCfg.caddy.generated.caddyfile;
          caddyfile-zhiyuan = pickFile "Caddyfile.zhiyuan" zhiyuanCfg.caddy.generated.caddyfile;
          caddyfile-ftp = pickFile "Caddyfile.ftp" ftpCfg.caddy.generated.caddyfile;
          repositories-siyuan = pickFile "repositories.siyuan.csv" siyuanCfg.caddy.generated.repositoriesCsv;
          repositories-zhiyuan = pickFile "repositories.zhiyuan.csv" zhiyuanCfg.caddy.generated.repositoriesCsv;
          repositories-ftp = pickFile "repositories.ftp.csv" ftpCfg.caddy.generated.repositoriesCsv;
          local-repositories-siyuan = pickFile "local-repositories.siyuan.txt" siyuanCfg.caddy.generated.localRepositoriesTxt;
          local-repositories-zhiyuan = pickFile "local-repositories.zhiyuan.txt" zhiyuanCfg.caddy.generated.localRepositoriesTxt;
          local-repositories-ftp = pickFile "local-repositories.ftp.txt" ftpCfg.caddy.generated.localRepositoriesTxt;
          rsync-gateway-siyuan = siyuanCfg.rsyncGateway.generatedConfig;
          rsync-gateway-zhiyuan = zhiyuanCfg.rsyncGateway.generatedConfig;
        }
      );

      # Built by the frontend flake's own docker.nix (nix2container).
      # PUBLIC_SITE_NAME is inlined by Astro/Vite at build time, so each site
      # needs its own frontend build; both images share the name
      # mirror-frontend:latest and only one is loaded per host.
      frontendImages =
        let
          frontendPackages = inputs.frontend.packages.${system};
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
        {
          image-frontend-siyuan = frontendImageFor "Siyuan";
          image-frontend-zhiyuan = frontendImageFor "Zhiyuan";
        };
    in
    {
      packages = {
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
          mirror-repo-size-collector
          rotate-gitlab-credentials
          validate-ban-dream-mmdb
          yadex
          ;
      }
      // containerImages
      // lib.optionalAttrs (sisyphusSchemaPython != null) {
        sisyphus-schema-python = sisyphusSchemaPython;
      }
      // generatedSiteArtifacts
      // frontendImages;
    };
}
