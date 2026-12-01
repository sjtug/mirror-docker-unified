# Git smart-HTTP backend Quadlet container.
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
in
{
  options.mirror.gitBackend = {
    enable = lib.mkEnableOption "Git smart-HTTP backend container" // {
      default = true;
    };
    dataDir = lib.mkOption {
      type = lib.types.str;
      default = "${cfg.storage.hostDir}/git";
      defaultText = lib.literalExpression ''"''${config.mirror.storage.hostDir}/git"'';
      description = "Host path for Git mirror repositories.";
    };
  };

  config = lib.mkIf (cfg.enable && cfg.gitBackend.enable) {
    virtualisation.quadlet.containers.git-backend =
      lib.recursiveUpdate (quadletLib.withNix2ContainerImage quadletCfg.podman mirrorImages.git-backend)
        {
          containerConfig = {
            ContainerName = "${cfg.site}-git-backend";
            Network = [ nets.ipv6-service-net.ref ];
            NetworkAlias = [ "git-backend" ];
            Volume = [
              "${cfg.gitBackend.dataDir}:/git:ro"
            ];
            LogDriver = "journald";
          };
          serviceConfig = {
            Restart = "always";
          }
          // quadletLib.mkMemLimits { memoryMax = "8G"; };
        };
  };
}
