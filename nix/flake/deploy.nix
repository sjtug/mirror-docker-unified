# Multi-host remote SSH deployment via serokell/deploy-rs with automatic
# magic rollback if activation breaks SSH reachability.
{
  self,
  inputs,
  fleet,
  ...
}:
let
  inherit (inputs.nixpkgs) lib;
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

  mkNode = name: _: {
    hostname = name;
    profiles.system-manager = {
      user = "root";
      profilePath = "/nix/var/nix/profiles/deploy-system-manager";
      path = activateSystemManager self.systemConfigs.${name};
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

    nodes = lib.mapAttrs mkNode fleet.hosts;
  };

  perSystem =
    { inputs', ... }:
    {
      apps.deploy = inputs'.deploy-rs.apps.default;
    };
}
