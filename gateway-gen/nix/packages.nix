# In-tree gateway-gen package definition.
{
  lib,
  python3Packages,
  sisyphus-schema-python,
}:
{
  gateway-gen = python3Packages.buildPythonApplication {
    pname = "gateway-gen";
    version = "0.0.1";
    pyproject = false;

    src = lib.fileset.toSource {
      root = ../src;
      fileset = lib.fileset.unions [
        ../src/config.py
        ../src/gateway-gen.py
        ../src/gateway_gen_test.py
      ];
    };

    dependencies =
      (with python3Packages; [
        loguru
        toml
      ])
      ++ [ sisyphus-schema-python ];

    nativeCheckInputs = [ python3Packages.pytestCheckHook ];

    dontBuild = true;

    installPhase = ''
      runHook preInstall
      install -Dm644 config.py -t "$out/libexec/gateway-gen"
      install -Dm755 gateway-gen.py "$out/bin/gateway-gen"
      runHook postInstall
    '';

    makeWrapperArgs = [
      "--prefix"
      "PYTHONPATH"
      ":"
      "${placeholder "out"}/libexec/gateway-gen"
    ];

    preCheck = ''
      export PYTHONPATH="$PWD''${PYTHONPATH:+:$PYTHONPATH}"
    '';

    meta = {
      description = "rsync-gateway TOML config generator";
      mainProgram = "gateway-gen";
    };
  };
}
