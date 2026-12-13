# Sisyphus — mirror synchronization manager for SJTUG (Rust).
{
  lib,
  rustPlatform,
  sisyphusSrc,
}:
let
  cleanSisyphusSrc =
    src:
    if builtins.isPath src then
      lib.cleanSourceWith {
        inherit src;
        filter =
          path: type:
          let
            base = baseNameOf (toString path);
          in
          !(
            (
              type == "directory"
              && (
                base == "target" || base == ".git" || base == ".direnv" || base == ".venv" || base == "__pycache__"
              )
            )
            || lib.hasPrefix "result" base
          );
      }
    else
      src;

  cleanedSrc = cleanSisyphusSrc sisyphusSrc;

  cargoToml = lib.importTOML "${cleanedSrc}/Cargo.toml";
  version =
    if builtins.isString (cargoToml.package.version or null) then
      cargoToml.package.version
    else
      cargoToml.workspace.package.version;
in
rustPlatform.buildRustPackage {
  pname = "sisyphus";
  inherit version;

  src = cleanedSrc;

  cargoLock.lockFile = "${cleanedSrc}/Cargo.lock";

  cargoBuildFlags = [
    "--package"
    "sisyphus"
  ];

  cargoTestFlags = [
    "--workspace"
    "--exclude"
    "sisyphus-schema-python"
  ];

  doCheck = true;

  passthru = {
    hasSchemaPython = true;
    cleanSrc = cleanSisyphusSrc;
  };

  meta = {
    description = "Mirror synchronization manager for SJTUG";
    homepage = "https://git.a-stable.com/SJTUG/sisyphus";
    license = lib.licenses.asl20;
    mainProgram = "sisyphus";
  };
}
