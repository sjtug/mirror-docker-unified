# Shared rootful Podman + Quadlet configuration for non-NixOS hosts.
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.podman;
  qCfg = config.virtualisation.quadlet;
  resourceUnits = lib.attrValues qCfg.networks ++ lib.attrValues qCfg.volumes;
in
{
  imports = [
    inputs.quadlet-nix.systemManagerModules.default
  ];

  options.services.podman = {
    disableSelinuxLabeling = lib.mkEnableOption "disabling Podman SELinux container labeling via /etc/containers/containers.conf";
  };

  config = {

    virtualisation.quadlet = {
      enable = true;
      autoPrune.enable = lib.mkDefault true;
    };

    # Keep idempotent Quadlet network/volume creation units from restarting on
    # nixpkgs/PATH bumps: containers (including `sisyphus-sync@.service` workers)
    # depend on them via `Requires=`, so restarting them stops every active sync
    # job. Also prevent timer-driven `quadlet-prune.service` from running
    # synchronously inside system-manager's 30s activation timeout.
    systemd.services = lib.mkIf qCfg.enable (
      lib.genAttrs' resourceUnits (
        obj:
        lib.nameValuePair obj.serviceName {
          restartIfChanged = false;
        }
      )
      // lib.optionalAttrs qCfg.autoPrune.enable {
        quadlet-prune.restartIfChanged = false;
      }
    );

    environment.systemPackages = [
      pkgs.podman
      pkgs.skopeo
    ];

    # Provide self-contained rootful Podman container policy and registry search
    # config on non-NixOS hosts. `replaceExisting = true` safely backs up any
    # distro-provided files before linking.
    environment.etc = {
      "containers/policy.json" = {
        replaceExisting = true;
        text = builtins.toJSON {
          default = [
            { type = "insecureAcceptAnything"; }
          ];
        };
      };
      "containers/registries.conf" = {
        replaceExisting = true;
        text = ''
          unqualified-search-registries = ["docker.io"]
        '';
      };
    }
    // lib.optionalAttrs cfg.disableSelinuxLabeling {
      "containers/containers.conf" = {
        replaceExisting = true;
        text = ''
          [containers]
          label = false
        '';
      };
    };
  };
}
