# S3-backed rsync mirroring suite for SJTUG (rsync-gateway, rsync-fetcher, rsync-gc).
{
  lib,
  rustPlatform,
  fetchFromGitHub,
  pkg-config,
  zstd,
  nix-update-script,
}:
rustPlatform.buildRustPackage (finalAttrs: {
  pname = "rsync-sjtug";
  version = "0.4.19";

  src = fetchFromGitHub {
    owner = "sjtug";
    repo = "rsync-sjtug";
    tag = "v${finalAttrs.version}";
    hash = "sha256-OZcyQHAp37STI06M4srHxZx6V+Gi1EhBeaF1nOjWay0=";
  };

  patches = [
    ./0001-gc-fix-stale-leak-and-lock-contention.patch
    ./0002-fetcher-skip-noop-revision.patch
  ];

  cargoHash = "sha256-cFp5MzP+hvItPXk3q/wSIcLiJvtbWzb6XMhzFJyHyKQ=";

  nativeBuildInputs = [ pkg-config ];
  buildInputs = [ zstd ];

  env.SQLX_OFFLINE = "true";

  # Workspace tests require a live PostgreSQL 16 instance (see upstream flake.nix).
  doCheck = false;

  passthru.updateScript = nix-update-script { extraArgs = [ "--flake" ]; };

  meta = {
    description = "S3-backed rsync mirroring suite for SJTUG (rsync-gateway, rsync-fetcher, rsync-gc)";
    homepage = "https://github.com/sjtug/rsync-sjtug";
    license = lib.licenses.mit;
    mainProgram = "rsync-gateway";
  };
})
