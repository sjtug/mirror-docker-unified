# Site-specific mirror frontend Quadlet container.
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
  options.mirror.frontend.enable = lib.mkEnableOption "site-specific mirror frontend container" // {
    default = true;
  };

  config = lib.mkIf (cfg.enable && cfg.frontend.enable) {
    virtualisation.quadlet.containers.frontend =
      lib.recursiveUpdate
        (quadletLib.withNix2ContainerImage quadletCfg.podman mirrorImages."frontend-${cfg.site}")
        {
          containerConfig = {
            ContainerName = "${cfg.site}-frontend";
            Network = [ nets.ipv6-service-net.ref ];
            NetworkAlias = [ "frontend" ];
            StopTimeout = 15;
            Ulimit = quadletLib.defaultUlimits;
            LogDriver = "journald";
          };
          serviceConfig = {
            Restart = "always";
          }
          // quadletLib.mkMemLimits { memoryMax = "1G"; };
        };
  };
}
