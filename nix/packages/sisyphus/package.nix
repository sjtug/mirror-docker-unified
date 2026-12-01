# Sisyphus — mirror synchronization manager for SJTUG (Rust).
{
  lib,
  rustPlatform,
  sisyphusSrc,
}:
let
  cleanedSrc =
    if builtins.isPath sisyphusSrc then
      lib.cleanSourceWith {
        src = sisyphusSrc;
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
      sisyphusSrc;

  cargoToml = lib.importTOML "${cleanedSrc}/Cargo.toml";
in
rustPlatform.buildRustPackage {
  pname = "sisyphus";
  version = cargoToml.package.version;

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
  };

  meta = {
    description = "Mirror synchronization manager for SJTUG";
    homepage = "https://git.a-stable.com/SJTUG/sisyphus";
    license = lib.licenses.asl20;
    mainProgram = "sisyphus";
  };
}
