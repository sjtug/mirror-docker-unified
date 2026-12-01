# Shared sops-nix configuration for all managed hosts.
{
  config,
  inputs,
  lib,
  ...
}:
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

  # sops-install-secrets looks up group `keys` and falls back to `nogroup`, which
  # does not exist on Fedora (Fedora ships `nobody` instead). Ensure `userborn`
  # creates `keys` before `sops-install-secrets.service` runs.
  users.groups.keys = { };

  systemd.services.sops-install-secrets =
    lib.mkIf (config.sops.secrets != { } || config.sops.templates != { })
      {
        shipLogs = true;
      };
}
