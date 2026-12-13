# Intelligent S3-backed caching proxy for SJTUG mirrors.
{
  lib,
  rustPlatform,
  fetchFromGitHub,
  pkg-config,
  aws-lc,
  zstd,
  rust-jemalloc-sys,
  cacert,
  nix-update-script,
}:
rustPlatform.buildRustPackage (finalAttrs: {
  pname = "mirror-intel";
  version = "1.0.0-rc2";

  src = fetchFromGitHub {
    owner = "sjtug";
    repo = "mirror-intel";
    tag = "v${finalAttrs.version}";
    hash = "sha256-XlhkxQdVJiu2YHDvAp1n/ZsNrbjKxo9IEmY4O/+xXmk=";
  };

  patches = [
    ./0001-omniflake-tarball-mirror.patch
    ./0002-flutter-unified-routes-and-ondemand-cache.patch
  ];

  cargoHash = "sha256-VHU5pPGiHj9Fg8ndAEKjcZ8FAe2Qa5CJki5iycBlvUk=";

  nativeBuildInputs = [ pkg-config ];
  buildInputs = [
    aws-lc
    rust-jemalloc-sys
    zstd
  ];
  nativeCheckInputs = [ cacert ];

  passthru.updateScript = nix-update-script { extraArgs = [ "--flake" ]; };

  meta = {
    description = "Intelligent S3-backed caching proxy for SJTUG mirrors";
    homepage = "https://github.com/sjtug/mirror-intel";
    license = lib.licenses.asl20;
    mainProgram = "mirror-intel";
  };
})
