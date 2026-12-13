# Shared Nix helper library used by flake-parts modules, system-manager
# modules, container builders, and flake checks.
{ lib }:
{
  # Import [normal `.nix` files] and [folders containing `default.nix`].
  scanPaths =
    path:
    map (f: (path + "/${f}")) (
      builtins.attrNames (
        lib.attrsets.filterAttrs (
          name: type:
          (!lib.strings.hasPrefix "_" name) # omit _-prefixed entries
          && (
            (type == "directory") # include directories
            || (
              (name != "default.nix") # ignore default.nix
              && (lib.strings.hasSuffix ".nix" name) # include .nix files
            )
          )
        ) (builtins.readDir path)
      )
    );

  # Return abstract path according to project root (two levels above nix/lib/).
  relativeToRoot = lib.path.append ../..;

  # Shared upstream container image pins referenced across multiple host modules.
  images = {
    vector = "docker.io/timberio/vector:0.55.0-alpine";
  };

  quadlet = import ./quadlet.nix;
  monitoringConfigs = import ./monitoring-configs.nix;
}
