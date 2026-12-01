# Public flake library helpers (`flake.lib.withSisyphusSrc`).
{
  inputs,
  supportedSystems,
  mkSisyphusTooling,
  ...
}:
{
  flake.lib.withSisyphusSrc =
    sisyphusSrc:
    let
      inherit (inputs.nixpkgs) lib;
      toolingBySystem = lib.genAttrs supportedSystems (
        system:
        let
          pkgs = inputs.nixpkgs.legacyPackages.${system};
        in
        {
          tooling = mkSisyphusTooling { inherit pkgs sisyphusSrc; };
        }
      );
    in
    {
      packages = lib.genAttrs supportedSystems (
        system:
        let
          inherit (toolingBySystem.${system}) tooling;
        in
        {
          inherit (tooling) virtualenv-dev;
          inherit (tooling.mirrorPkgs) sisyphus caddy-gen gateway-gen;
        }
        // lib.optionalAttrs (tooling.sisyphusSchemaPython != null) {
          sisyphus-schema-python = tooling.sisyphusSchemaPython;
        }
      );
    };
}
