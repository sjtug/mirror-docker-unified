# PyO3 Python bindings (`sisyphus_schema`) for the canonical Sisyphus KDL schema loader.
#
# Defaults to the shared pinned `sisyphus.src` gated by existence of the Rust
# workspace binding crate (`crates/sisyphus-schema-python` + `Cargo.lock`).
{
  lib,
  stdenv,
  cargo,
  rustc,
  rustPlatform,
  python3Packages,
  libiconv,
  sisyphus,
  sisyphusSrc ? sisyphus.src,
}:
let
  isMissingSchemaBinding =
    sisyphusSrc == sisyphus.src && !(sisyphus.passthru.hasSchemaPython or false);

  # Check path existence without interpolating a raw local path into the store
  # (which would copy large ignored directories like `target/`).
  pathExistsIn =
    src: rel:
    if builtins.isPath src then
      builtins.pathExists (src + "/${rel}")
    else
      builtins.pathExists "${src}/${rel}";

  hasBindingCrate =
    sisyphusSrc != null
    && !isMissingSchemaBinding
    && pathExistsIn sisyphusSrc "Cargo.lock"
    && pathExistsIn sisyphusSrc "crates/sisyphus-schema-python/Cargo.toml"
    && pathExistsIn sisyphusSrc "crates/sisyphus-schema-python/pyproject.toml";

  # Filter local path sources so build artifacts (target/, .git/, etc.) never
  # enter the Nix store, reusing the canonical filter from `sisyphus`.
  cleanedSrc = sisyphus.passthru.cleanSrc sisyphusSrc;
in
if !hasBindingCrate then
  null
else
  let
    pyproject = lib.importTOML "${cleanedSrc}/crates/sisyphus-schema-python/pyproject.toml";
    crateCargoToml = lib.importTOML "${cleanedSrc}/crates/sisyphus-schema-python/Cargo.toml";
    rootCargoToml = lib.importTOML "${cleanedSrc}/Cargo.toml";
    cargoVersion = crateCargoToml.package.version or null;
    version =
      if builtins.isString cargoVersion then
        cargoVersion
      else if
        (cargoVersion.workspace or false)
        && builtins.isString (rootCargoToml.workspace.package.version or null)
      then
        rootCargoToml.workspace.package.version
      else if builtins.isString (pyproject.project.version or null) then
        pyproject.project.version
      else
        throw "sisyphus-schema-python: unable to determine version from crates/sisyphus-schema-python/Cargo.toml, workspace.package.version, or pyproject.toml";
  in
  python3Packages.buildPythonPackage {
    pname = pyproject.project.name or "sisyphus-schema";
    inherit version;
    pyproject = true;

    src = cleanedSrc;

    buildAndTestSubdir = "crates/sisyphus-schema-python";

    cargoDeps = rustPlatform.importCargoLock {
      lockFile = "${cleanedSrc}/Cargo.lock";
    };

    nativeBuildInputs = [
      cargo
      rustc
      rustPlatform.cargoSetupHook
      rustPlatform.maturinBuildHook
    ];

    buildInputs = lib.optionals stdenv.hostPlatform.isDarwin [ libiconv ];

    pythonImportsCheck = [ "sisyphus_schema" ];

    nativeCheckInputs = [ python3Packages.pytestCheckHook ];
    enabledTestPaths = [ "crates/sisyphus-schema-python/tests/test_sisyphus_schema.py" ];

    meta = {
      description = "Python bindings for the canonical Sisyphus KDL configuration schema loader";
      homepage = "https://git.a-stable.com/SJTUG/sisyphus";
      license = lib.licenses.asl20;
    };
  }
