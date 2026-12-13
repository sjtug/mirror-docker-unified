# Sisyphus KDL v2.0.0 Language Server (`sisyphus-lsp`).
#
# Defaults to the shared pinned `sisyphus.src`, returning `null` when building
# against older revisions that predate `crates/sisyphus-lsp`.
{
  lib,
  rustPlatform,
  sisyphus,
  sisyphusSrc ? sisyphus.src,
}:
let
  pathExistsIn =
    src: rel:
    if builtins.isPath src then
      builtins.pathExists (src + "/${rel}")
    else
      builtins.pathExists "${src}/${rel}";

  hasLspCrate =
    sisyphusSrc != null
    && pathExistsIn sisyphusSrc "Cargo.lock"
    && pathExistsIn sisyphusSrc "crates/sisyphus-lsp/Cargo.toml";

  cleanedSrc = sisyphus.passthru.cleanSrc sisyphusSrc;
in
if !hasLspCrate then
  null
else
  let
    rootCargoToml = lib.importTOML "${cleanedSrc}/Cargo.toml";
    crateCargoToml = lib.importTOML "${cleanedSrc}/crates/sisyphus-lsp/Cargo.toml";
    cargoVersion = crateCargoToml.package.version or null;
    version =
      if builtins.isString cargoVersion then cargoVersion else rootCargoToml.workspace.package.version;
  in
  rustPlatform.buildRustPackage {
    pname = "sisyphus-lsp";
    inherit version;

    src = cleanedSrc;

    cargoLock.lockFile = "${cleanedSrc}/Cargo.lock";

    cargoBuildFlags = [
      "--package"
      "sisyphus-lsp"
    ];

    cargoTestFlags = [
      "--package"
      "sisyphus-lsp"
    ];

    doCheck = true;

    meta = {
      description = "Language Server Protocol (LSP) server for Sisyphus KDL v2.0.0 configurations";
      homepage = "https://git.a-stable.com/SJTUG/sisyphus";
      license = lib.licenses.asl20;
      mainProgram = "sisyphus-lsp";
    };
  }
