# MirrorZ genisolist reference implementation and public OS/app include configs.
{
  lib,
  stdenvNoCC,
  fetchFromGitHub,
  python3,
  makeWrapper,
}:
stdenvNoCC.mkDerivation rec {
  pname = "genisolist";
  version = "0-unstable-2026-11-08";

  src = fetchFromGitHub {
    owner = "mirrorz-org";
    repo = "genisolist";
    rev = "9ce0e97d7b92ff4ea675a1ee0d36c64c2c25d0a3";
    hash = "sha256-cWsNfTxduV+dx6z0y5g41YjBG6xkHrK24emD1ypEVLk=";
  };

  nativeBuildInputs = [ makeWrapper ];

  dontBuild = true;

  installPhase = ''
    runHook preInstall
    mkdir -p "$out/share/genisolist" "$out/bin"
    cp genisolist.py version.py "$out/share/genisolist/"
    cp -r includes "$out/share/genisolist/"
    makeWrapper ${lib.getExe python3} "$out/bin/genisolist" \
      --add-flags "$out/share/genisolist/genisolist.py" \
      --set PYTHONPATH "$out/share/genisolist"
    runHook postInstall
  '';

  meta = {
    description = "MirrorZ ISO/installer download list generator and public config catalog";
    homepage = "https://github.com/mirrorz-org/genisolist";
    license = lib.licenses.mit;
    mainProgram = "genisolist";
  };
}
