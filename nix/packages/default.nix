# Upstream services and patched tools built from source for the container
# images in nix/containers/ (plus the pinned MaxMind GeoIP database),
# merged with in-tree component package sets passed via `inTreePackageFiles`.
{
  lib,
  callPackage,
  inTreePackageFiles ? [ ],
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
    && name != "sisyphus-schema-python"
    && builtins.pathExists (./. + "/${name}/package.nix")
  ) (builtins.readDir ./.);

  localPackages =
    lib.mapAttrs (name: _: callPackage (./. + "/${name}/package.nix") { }) packageDirs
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
// inTreePackages
