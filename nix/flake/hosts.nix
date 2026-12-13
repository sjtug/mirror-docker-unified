# system-manager modules and per-host configurations (`mirror-siyuan`,
# `mirror-zhiyuan`, `mirror-ftp`, `g-storage`).
{
  self,
  inputs,
  nixLib,
  withSystem,
  ...
}:
let
  inherit (nixLib) relativeToRoot;
  inherit (inputs.nixpkgs) lib;

  fleet = import (relativeToRoot "hosts/_fleet/inventory.nix") { inherit lib relativeToRoot; };

  mkFleetHost =
    name: extraModules:
    let
      host = fleet.hosts.${name};
    in
    withSystem "x86_64-linux" (
      { mirrorHostArgs, ... }:
      inputs.system-manager.lib.makeSystemConfig {
        specialArgs = {
          inherit
            self
            inputs
            nixLib
            fleet
            ;
          inherit (mirrorHostArgs) mirrorImages mirrorPackages;
        };
        modules = [
          {
            services.mihomo.geoipFile = lib.mkDefault mirrorHostArgs.mirrorPackages.clash-geoip;
          }
          host.module
        ]
        ++ lib.optional (fleet.mirrors ? ${name}) {
          mirror = {
            inherit (host) site domain;
            sisyphus.configFile = host.configFile;
          };
        }
        ++ extraModules;
      }
    );
in
{
  _module.args = { inherit fleet mkFleetHost; };

  flake = {
    systemManagerModules = {
      common = relativeToRoot "nix/modules/common";
      mirror-host = relativeToRoot "nix/modules/mirror-host";
      monitor-host = relativeToRoot "nix/modules/monitor-host";
    };

    systemConfigs = lib.mapAttrs (name: _: mkFleetHost name [ ]) fleet.hosts;
  };
}
