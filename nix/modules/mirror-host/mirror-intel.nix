# mirror-intel caching reverse proxy Quadlet container.
{
  config,
  lib,
  pkgs,
  mirrorImages,
  nixLib,
  ...
}:
let
  cfg = config.mirror;
  quadletCfg = config.virtualisation.quadlet;
  quadletLib = nixLib.quadlet { inherit lib pkgs; };
  nets = quadletCfg.networks;
  extraAddHosts = lib.concatLists (
    lib.mapAttrsToList (host: ips: map (ip: "${host}:${ip}") ips) cfg.extraHosts
  );
in
{
  options.mirror.mirrorIntel = {
    enable = lib.mkEnableOption "mirror-intel caching reverse proxy container" // {
      default = true;
    };
    cacheDir = lib.mkOption {
      type = lib.types.str;
      default = "${cfg.storage.hostDir}/mirror-intel-cache";
      defaultText = lib.literalExpression ''"''${config.mirror.storage.hostDir}/mirror-intel-cache"'';
      description = "Host path for mirror-intel cache directory.";
    };
    memoryMax = lib.mkOption {
      type = lib.types.str;
      default = "15G";
    };
  };

  config = lib.mkIf (cfg.enable && cfg.mirrorIntel.enable) {
    virtualisation.quadlet.containers.mirror-intel =
      lib.recursiveUpdate (quadletLib.withNix2ContainerImage quadletCfg.podman mirrorImages.mirror-intel)
        {
          unitConfig = {
            After = [ "sops-install-secrets.service" ];
            Wants = [ "sops-install-secrets.service" ];
          };
          containerConfig = {
            ContainerName = "${cfg.site}-mirror-intel";
            Network = [ nets.ipv6-service-net.ref ];
            NetworkAlias = [ "mirror-intel" ];
            AddHost = extraAddHosts;
            EnvironmentFile = [ config.sops.secrets."mirror/mirror-intel.env".path ];
            Environment = {
              RUST_LOG = "info";
            };
            Volume = [
              "${cfg.gaiConf}:/etc/gai.conf:ro"
              "${cfg.mirrorIntel.cacheDir}:/mnt/cache"
              "${cfg.storage.hostDir}:${cfg.storage.containerDir}:ro"
            ];
            Ulimit = quadletLib.defaultUlimits;
            LogDriver = "journald";
          };
          serviceConfig = {
            Restart = "always";
          }
          // quadletLib.mkMemLimits { memoryMax = cfg.mirrorIntel.memoryMax; };
        };
  };
}
