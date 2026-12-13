# Relocatable Sisyphus mirror-workers bundle mounted read-only at
# `/opt/mirror-workers` inside `sisyphus-sync@.service` worker containers.
#
# Deliberately skips `patchShebangs` so scripts keep `/bin/bash` and
# `/usr/bin/env python3` (resolved inside the container image rather than
# leaking host `/nix/store/...` paths into the container mount).
{
  stdenvNoCC,
  bash,
  shellcheck,
  nixLib,
  workersSrc ? nixLib.relativeToRoot "sisyphus/workers",
}:
stdenvNoCC.mkDerivation {
  pname = "mirror-workers";
  version = "0.1.0";

  src = workersSrc;
  dontBuild = true;
  dontPatchShebangs = true;
  dontFixup = true;

  nativeCheckInputs = [
    bash
    shellcheck
  ];
  doCheck = true;

  checkPhase = ''
    runHook preCheck
    for f in lib/*.bash bin/*; do
      head_line=$(head -n 1 "$f")
      case "$head_line" in
        *bash*)
          bash -n "$f"
          shellcheck -x -S warning "$f"
          ;;
        */sh*)
          bash -n "$f"
          shellcheck -x -S warning "$f"
          ;;
      esac
    done
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall
    mkdir -p "$out/bin" "$out/lib" "$out/python" "$out/share"
    cp -a bin/. "$out/bin/"
    cp -a lib/. "$out/lib/"
    cp -a python/. "$out/python/"
    cp -a share/. "$out/share/"
    find "$out" -type d -name '__pycache__' -exec rm -rf {} +
    find "$out" -type f -name '*.pyc' -delete
    chmod 0755 "$out/bin/"*
    runHook postInstall
  '';
}
