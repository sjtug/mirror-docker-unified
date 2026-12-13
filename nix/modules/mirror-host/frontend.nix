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
  options.mirror.frontend = {
    enable = lib.mkEnableOption "site-specific mirror frontend container" // {
      default = true;
    };
    image = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      default = null;
      description = "nix2container frontend image derivation; falls back to `mirrorImages.\"frontend-\${site}\"` if unset.";
    };
  };

  config =
    let
      fallbackKey = "frontend-${cfg.site}";
      resolvedImage =
        if cfg.frontend.image != null then
          cfg.frontend.image
        else if mirrorImages ? ${fallbackKey} then
          mirrorImages.${fallbackKey}
        else
          null;
    in
    lib.mkIf (cfg.enable && cfg.frontend.enable) {
      assertions = [
        {
          assertion = resolvedImage != null;
          message = "mirror.frontend.enable is true for site '${cfg.site}', but neither mirror.frontend.image nor mirrorImages.\"${fallbackKey}\" is set.";
        }
      ];

      virtualisation.quadlet.containers.frontend =
        lib.recursiveUpdate (quadletLib.withNix2ContainerImage quadletCfg.podman resolvedImage)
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
