# apt-mirror (pinned upstream commit, patched).
{
  lib,
  stdenv,
  fetchFromGitHub,
  perl,
  nix-update-script,
}:
stdenv.mkDerivation {
  pname = "apt-mirror";
  version = "0.5.4-unstable-2022-12-13";

  src = fetchFromGitHub {
    owner = "apt-mirror";
    repo = "apt-mirror";
    rev = "088fa51357602ed4cea263b8eeff5c5365fcac63";
    hash = "sha256-cTt6tQflBuwU84B3GCZqvS95XPtMMUrM/YUVy4Y9eBg=";
  };

  patchFlags = [ "-p0" ];
  patches = [ ./apt-mirror-icon2x.patch ];

  postPatch = ''
    substituteInPlace apt-mirror --replace-fail '#!/usr/bin/perl' '#!${lib.getExe perl}'
  '';

  dontBuild = true;

  installPhase = ''
    runHook preInstall
    install -Dm755 apt-mirror "$out/bin/apt-mirror"
    runHook postInstall
  '';

  passthru.updateScript = nix-update-script {
    extraArgs = [
      "--flake"
      "--version=branch"
    ];
  };

  meta = {
    description = "Mirroring tool for Debian and Ubuntu APT repositories";
    homepage = "https://github.com/apt-mirror/apt-mirror";
    license = lib.licenses.gpl2Only;
    mainProgram = "apt-mirror";
  };
}
