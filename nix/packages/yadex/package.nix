# Lightweight Rust directory index responder from USTCLUG.
{
  lib,
  rustPlatform,
  fetchFromGitHub,
  nix-update-script,
}:
rustPlatform.buildRustPackage (finalAttrs: {
  pname = "yadex";
  version = "0.1.4";

  src = fetchFromGitHub {
    owner = "ustclug";
    repo = "yadex";
    tag = "v${finalAttrs.version}";
    hash = "sha256-CCir0zgfPw3C/EWU+gV7WIlTjgA1/jK2OjoR3Ed85qs=";
  };

  cargoHash = "sha256-aoSDiGIEnm15vg8889tNVRipjnwUEvsU5Wdj22SZ1H0=";

  postInstall = ''
    install -Dm644 ${./index.html} $out/share/yadex/index.html
  '';

  passthru = {
    defaultTemplate = ./index.html;
    updateScript = nix-update-script { extraArgs = [ "--flake" ]; };
  };

  meta = {
    description = "Lightweight directory index responder for mirror sites";
    homepage = "https://github.com/ustclug/yadex";
    license = lib.licenses.gpl3Plus;
    mainProgram = "yadex";
  };
})
