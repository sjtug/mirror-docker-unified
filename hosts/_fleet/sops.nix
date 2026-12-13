# Fleet-level sops-nix runtime secret provisioning for all SJTUG managed hosts.
{
  config,
  inputs,
  lib,
  nixLib,
  ...
}:
let
  mihomoCfg = config.services.mihomo;
in
{
  imports = [
    inputs.sops-nix.nixosModules.sops
  ];

  # All managed hosts decrypt SOPS files using their host Ed25519 SSH key
  # (matching the `ssh-ed25519` age recipients in `.sops.yaml`).
  sops = {
    age.sshKeyFile = lib.mkDefault "/etc/ssh/ssh_host_ed25519_key";
    validateSopsFiles = true;
  };

  runtimeFiles.readyUnits = [ "sops-install-secrets.service" ];

  # sops-install-secrets looks up group `keys` and falls back to `nogroup`, which
  # does not exist on Fedora (Fedora ships `nobody` instead). Ensure `userborn`
  # creates `keys` before `sops-install-secrets.service` runs.
  users.groups.keys = { };

  systemd.services.sops-install-secrets =
    lib.mkIf (config.sops.secrets != { } || config.sops.templates != { })
      {
        shipLogs = true;
      };

  # Wire mihomo's shared SOPS config only when mihomo is enabled on the host.
  sops.secrets = lib.optionalAttrs mihomoCfg.enable {
    "mihomo/config.yaml" = {
      sopsFile = nixLib.relativeToRoot "secrets/shared/mihomo.sops.yaml";
      format = "yaml";
      key = "";
      mode = "0400";
      restartUnits = [ "mihomo.service" ];
    };
  };

  services.mihomo.configFile = lib.mkIf mihomoCfg.enable (
    lib.mkDefault config.sops.secrets."mihomo/config.yaml".path
  );
}
