# ftpsync (Debian archvsync, patched).
{
  stdenv,
  fetchFromGitLab,
  nix-update-script,
}:
stdenv.mkDerivation {
  pname = "archvsync";
  version = "unstable-2018-05-13";

  src = fetchFromGitLab {
    domain = "salsa.debian.org";
    owner = "mirror-team";
    repo = "archvsync";
    rev = "57af581ff28a452f053f40639721bb279e1f2cdb";
    hash = "sha256-CMvgMowTqRqYi+Sui5ahDYcBOmfynTVyufoIO8anSuU=";
  };

  patches = [ ./ftpsync.patch ];

  dontBuild = true;

  installPhase = ''
    mkdir -p $out
    cp -r . $out
  '';

  passthru.updateScript = nix-update-script {
    extraArgs = [
      "--flake"
      "--version=branch"
    ];
  };
}
