# Shared SJTUG host profile for full mirror hosts (`mirror-siyuan` and
# `mirror-zhiyuan`) that run S3/PostgreSQL/Git/mirrorz cross-site services
# (not imported by static-only `mirror-ftp`).
{
  config,
  fleet,
  lib,
  nixLib,
  ...
}:
{
  imports = [ ./mirror.nix ];

  mirror = {
    secrets = {
      workerS3 = lib.mkDefault true;
      workerPg = lib.mkDefault true;
      mirrorCloneEnv = lib.mkDefault (nixLib.relativeToRoot "secrets/mirrors/mirror-clone.sops.env");
      gitCredentials = lib.mkDefault (nixLib.relativeToRoot "secrets/mirrors/git-credentials.sops");
    };

    caddy = {
      sites = lib.mapAttrs' (
        _: h:
        lib.nameValuePair h.site {
          bases = lib.mkDefault [ h.domain ];
          config = lib.mkDefault h.configFile;
        }
      ) fleet.fullMirrors;
      # Keep `siyuan` ahead of `zhiyuan` when resolving duplicate unified repo
      # names, while automatically appending any newly added full-mirror site.
      siteOrder = lib.mkDefault (
        let
          sites = lib.attrNames config.mirror.caddy.sites;
          preferred = [
            "siyuan"
            "zhiyuan"
          ];
        in
        lib.intersectLists sites preferred ++ lib.subtractLists preferred sites
      );
    };

    sisyphus.siteConfigs = lib.mapAttrs' (
      _: h: lib.nameValuePair h.site (lib.mkDefault h.configFile)
    ) fleet.mirrors;
  };
}
