# system-manager modules and per-host configurations (`mirror-siyuan`,
# `mirror-zhiyuan`, `mirror-ftp`, `g-storage`).
{
  self,
  inputs,
  nixLib,
  mkMirrorHostArgs,
  ...
}:
let
  inherit (nixLib) relativeToRoot;

  mkHost =
    hostModule:
    let
      hostArgs = mkMirrorHostArgs self.packages.x86_64-linux;
    in
    inputs.system-manager.lib.makeSystemConfig {
      specialArgs = {
        inherit
          self
          inputs
          nixLib
          ;
        inherit (hostArgs) mirrorImages mirrorPackages;
      };
      modules = [ hostModule ];
    };
in
{
  flake = {
    systemManagerModules = {
      common = relativeToRoot "nix/modules/common";
      mirror-host = relativeToRoot "nix/modules/mirror-host";
      monitor-host = relativeToRoot "nix/modules/monitor-host";
    };

    systemConfigs = {
      mirror-siyuan = mkHost (relativeToRoot "hosts/mirror-siyuan");
      mirror-zhiyuan = mkHost (relativeToRoot "hosts/mirror-zhiyuan");
      mirror-ftp = mkHost (relativeToRoot "hosts/mirror-ftp");
      g-storage = mkHost (relativeToRoot "hosts/g-storage");
    };
  };
}
