# In-tree caddy-gen package definition.
{
  lib,
  python3Packages,
  sisyphus-schema-python,
}:
{
  caddy-gen = python3Packages.buildPythonApplication {
    pname = "caddy-gen";
    version = "0.0.1";
    pyproject = false;

    src = lib.fileset.toSource {
      root = ../src;
      fileset = lib.fileset.unions [
        ../src/build_blocks.py
        ../src/caddy-gen.py
        ../src/config.py
        ../src/config_loader.py
        ../src/config_loader_test.py
        ../src/node.py
        ../src/repos.py
        ../src/repos_test.py
        ../src/storage.py
      ];
    };

    dependencies =
      (with python3Packages; [
        loguru
        typing-extensions
      ])
      ++ [ sisyphus-schema-python ];

    nativeCheckInputs = [ python3Packages.pytestCheckHook ];

    dontBuild = true;

    installPhase = ''
      runHook preInstall
      install -Dm644 build_blocks.py config.py config_loader.py node.py repos.py storage.py -t "$out/libexec/caddy-gen"
      install -Dm755 caddy-gen.py "$out/bin/caddy-gen"
      runHook postInstall
    '';

    makeWrapperArgs = [
      "--prefix"
      "PYTHONPATH"
      ":"
      "${placeholder "out"}/libexec/caddy-gen"
    ];

    preCheck = ''
      export PYTHONPATH="$PWD''${PYTHONPATH:+:$PYTHONPATH}"
    '';

    meta = {
      description = "Caddyfile, repositories.csv, and local-repositories.txt generator";
      mainProgram = "caddy-gen";
    };
  };
}
