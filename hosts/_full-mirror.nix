# Shared host profile for full mirror hosts (`mirror-siyuan` and `mirror-zhiyuan`)
# that run S3/PostgreSQL/Git/mirrorz cross-site services (not imported by static-only `mirror-ftp`).
{ lib, ... }:
{
  mirror = {
    secrets = {
      mirrorIntelEnv = lib.mkDefault ../secrets/mirrors/mirror-intel.sops.env;
      mirrorCloneEnv = lib.mkDefault ../secrets/mirrors/mirror-clone.sops.env;
      gitCredentials = lib.mkDefault ../secrets/mirrors/git-credentials.sops;
      lugSecretsSh = lib.mkDefault ../secrets/mirrors/lug-secrets.sops.sh;
    };

    caddy.sites = lib.mkDefault {
      siyuan = {
        bases = [ "mirror.sjtu.edu.cn" ];
        config = ./mirror-siyuan/config.toml;
      };
      zhiyuan = {
        bases = [ "mirrors.sjtug.sjtu.edu.cn" ];
        config = ./mirror-zhiyuan/config.toml;
      };
    };

    sisyphus.siteConfigs = lib.mkDefault {
      siyuan = ./mirror-siyuan/config.toml;
      zhiyuan = ./mirror-zhiyuan/config.toml;
      ftp = ./mirror-ftp/config.toml;
    };
  };
}
