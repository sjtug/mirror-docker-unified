# SJTUG v2 mirror synchronization tool.
{
  lib,
  rustPlatform,
  fetchFromGitHub,
  pkg-config,
  aws-lc,
  zstd,
  rust-jemalloc-sys,
  cacert,
  git,
  nix-update-script,
}:
rustPlatform.buildRustPackage (finalAttrs: {
  pname = "mirror-clone";
  version = "1.0.0-rc2";

  src = fetchFromGitHub {
    owner = "sjtug";
    repo = "mirror-clone";
    tag = "v${finalAttrs.version}";
    leaveDotGit = true;
    postFetch = ''
      git -C "$out" rev-parse HEAD > "$out/.git_rev"
      rm -rf "$out/.git"
    '';
    hash = "sha256-qU2YT2WJ9brZNiAdCOW8KOrZ7ZkDI1CBOZWyW8j3CC8=";
  };

  cargoHash = "sha256-aqXn4AWsCLCREvGFNoKX+C7Yxht0N3rQWmE9Tr/oRws=";

  nativeBuildInputs = [ pkg-config ];
  buildInputs = [
    aws-lc
    rust-jemalloc-sys
    zstd
  ];
  nativeCheckInputs = [
    cacert
    git
  ];

  preBuild = ''
    export VERGEN_GIT_SHA="$(cat .git_rev)"
  '';

  passthru.updateScript = nix-update-script { extraArgs = [ "--flake" ]; };

  meta = {
    description = "SJTUG v2 mirror synchronization tool";
    homepage = "https://github.com/sjtug/mirror-clone";
    license = lib.licenses.asl20;
    mainProgram = "mirror-clone";
  };
})
