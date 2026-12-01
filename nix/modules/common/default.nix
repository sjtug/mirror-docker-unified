# Shared system-manager base module for all managed hosts.
{
  lib,
  pkgs,
  nixLib,
  ...
}:
{
  imports = nixLib.scanPaths ./.;

  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";

  environment.systemPackages = [
    pkgs.diskus
  ];
}
