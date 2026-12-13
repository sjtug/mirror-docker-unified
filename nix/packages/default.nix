# Upstream services and patched tools built from source for the container
# images in nix/containers/ (plus the pinned MaxMind GeoIP database),
# merged with in-tree component package sets passed via `inTreePackageFiles`.
{
  lib,
  callPackage,
  inTreePackageFiles ? [ ],
  nixLib ? import ../lib { inherit lib; },
  sisyphusSrc,
  python3Packages ? null,
}:
let
  pythonPkgOverrides = lib.optionalAttrs (python3Packages != null) {
    inherit python3Packages;
  };

  packageDirs = lib.filterAttrs (
    name: type:
    type == "directory"
    && name != "sisyphus"
    && name != "sisyphus-lsp"
    && name != "sisyphus-schema-python"
    && builtins.pathExists (./. + "/${name}/package.nix")
  ) (builtins.readDir ./.);

  localPackages =
    lib.mapAttrs (
      name: _:
      let
        pkgFile = ./. + "/${name}/package.nix";
        args = lib.functionArgs (import pkgFile);
      in
      callPackage pkgFile (lib.optionalAttrs (args ? nixLib) { inherit nixLib; })
    ) packageDirs
    // {
      sisyphus = callPackage ./sisyphus/package.nix { inherit sisyphusSrc; };
    };

  sisyphusSchemaPython = callPackage ./sisyphus-schema-python/package.nix (
    {
      inherit (localPackages) sisyphus;
      inherit sisyphusSrc;
    }
    // pythonPkgOverrides
  );

  sisyphusLsp = callPackage ./sisyphus-lsp/package.nix {
    inherit (localPackages) sisyphus;
    inherit sisyphusSrc;
  };

  inTreePackages = lib.mergeAttrsList (
    map (
      file:
      let
        args = lib.functionArgs (import file);
      in
      callPackage file (
        lib.optionalAttrs (args ? python3Packages) pythonPkgOverrides
        // lib.optionalAttrs (args ? sisyphus-schema-python) {
          sisyphus-schema-python = sisyphusSchemaPython;
        }
      )
    ) inTreePackageFiles
  );
in
localPackages
// lib.optionalAttrs (sisyphusSchemaPython != null) {
  sisyphus-schema-python = sisyphusSchemaPython;
}
// lib.optionalAttrs (sisyphusLsp != null) {
  sisyphus-lsp = sisyphusLsp;
}
// inTreePackages
