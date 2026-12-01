# Multi-host remote SSH deployment via serokell/deploy-rs with automatic
# magic rollback if activation breaks SSH reachability.
{
  self,
  inputs,
  ...
}:
let
  hostPkgs = inputs.nixpkgs.legacyPackages.x86_64-linux;
  deployLib = inputs.deploy-rs.lib.x86_64-linux;

  # Wrap a system-manager closure for deploy-rs activation on non-NixOS hosts:
  # ensure `nix-env` is on PATH even under sudo's `secure_path`, keep
  # system-manager's own profile/GC root in sync via `register-profile`, and
  # isolate deploy-rs's rollback profile path.
  activateSystemManager =
    systemConfig:
    let
      wrapped =
        (
          deployLib.activate.custom
          // {
            dryActivate = "${systemConfig}/bin/preActivationAssertions";
          }
        )
          systemConfig
          ''
            export PATH="/nix/var/nix/profiles/default/bin:${hostPkgs.nix}/bin:$PATH"
            ${systemConfig}/bin/register-profile
            ${systemConfig}/bin/activate
          '';
    in
    hostPkgs.runCommand "activatable-${systemConfig.name}" { } ''
      mkdir -p "$out"
      for f in ${wrapped}/*; do
        name=$(basename "$f")
        if [ "$name" != "activate-rs" ]; then
          ln -s "$f" "$out/$name"
        fi
      done
      cat > "$out/activate-rs" <<EOF
      #!${hostPkgs.runtimeShell}
      export PATH="/nix/var/nix/profiles/default/bin:${hostPkgs.nix}/bin:\$PATH"
      exec ${wrapped}/activate-rs "\$@"
      EOF
      chmod +x "$out/activate-rs"
    '';

  mkNode =
    {
      hostname,
      sshUser,
      systemConfig,
    }:
    {
      inherit hostname sshUser;
      profiles.system-manager = {
        user = "root";
        profilePath = "/nix/var/nix/profiles/deploy-system-manager";
        path = activateSystemManager systemConfig;
      };
    };
in
{
  flake.deploy = {
    user = "root";
    interactiveSudo = true;
    autoRollback = true;
    magicRollback = true;
    confirmTimeout = 60;
    # First activation loads nix2container images into rootful Podman via skopeo.
    activationTimeout = 600;

    nodes = {
      mirror-siyuan = mkNode {
        hostname = "mirror-siyuan";
        sshUser = "comonad";
        systemConfig = self.systemConfigs.mirror-siyuan;
      };
      mirror-zhiyuan = mkNode {
        hostname = "mirror-zhiyuan";
        sshUser = "comonad";
        systemConfig = self.systemConfigs.mirror-zhiyuan;
      };
      mirror-ftp = mkNode {
        hostname = "mirror-ftp";
        sshUser = "comonad";
        systemConfig = self.systemConfigs.mirror-ftp;
      };
      g-storage = mkNode {
        hostname = "g-storage";
        sshUser = "sjtug";
        systemConfig = self.systemConfigs.g-storage;
      };
    };
  };

  perSystem =
    { system, ... }:
    {
      apps.deploy = inputs.deploy-rs.apps.${system}.default;
    };
}
