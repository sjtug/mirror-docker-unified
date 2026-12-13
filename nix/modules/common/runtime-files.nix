# Shared readiness hook decoupling reusable modules from secret providers
# (e.g. sops-nix). Fleet adapters populate `runtimeFiles.readyUnits`.
{ lib, ... }:
{
  options.runtimeFiles = {
    readyUnits = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Systemd units that must complete before services consuming protected runtime files start (e.g. `sops-install-secrets.service`).";
    };
  };
}
