# In-tree collector scripts package definition.
{
  lib,
  diskus,
  python3Packages,
  sops,
}:
{
  mirror-repo-size-collector = python3Packages.buildPythonApplication {
    pname = "mirror-repo-size-collector";
    version = "0.0.1";
    pyproject = false;

    src = lib.fileset.toSource {
      root = ../.;
      fileset = ../mirror-repo-size-collector.py;
    };

    dontBuild = true;
    doCheck = false;

    installPhase = ''
      runHook preInstall
      install -Dm755 mirror-repo-size-collector.py "$out/bin/mirror-repo-size-collector"
      runHook postInstall
    '';

    makeWrapperArgs = [
      "--prefix"
      "PATH"
      ":"
      "${lib.makeBinPath [ diskus ]}"
    ];

    meta = {
      description = "Per-repository apparent size Prometheus textfile collector";
      mainProgram = "mirror-repo-size-collector";
    };
  };

  rotate-gitlab-credentials = python3Packages.buildPythonApplication {
    pname = "rotate-gitlab-credentials";
    version = "0.0.1";
    pyproject = false;

    src = lib.fileset.toSource {
      root = ../.;
      fileset = ../rotate-gitlab-credentials.py;
    };

    dontBuild = true;
    doCheck = false;

    installPhase = ''
      runHook preInstall
      install -Dm755 rotate-gitlab-credentials.py "$out/bin/rotate-gitlab-credentials"
      runHook postInstall
    '';

    makeWrapperArgs = [
      "--prefix"
      "PATH"
      ":"
      "${lib.makeBinPath [ sops ]}"
    ];

    meta = {
      description = "Self-rotate the SJTU GitLab PAT inside secrets/mirrors/git-credentials.sops";
      mainProgram = "rotate-gitlab-credentials";
    };
  };

  validate-ban-dream-mmdb = python3Packages.buildPythonApplication {
    pname = "validate-ban-dream-mmdb";
    version = "0.0.1";
    pyproject = false;

    src = lib.fileset.toSource {
      root = ../.;
      fileset = lib.fileset.unions [
        ../validate-ban-dream-mmdb.py
        ../test_validate_ban_dream_mmdb.py
      ];
    };

    dependencies = [ python3Packages.maxminddb ];

    dontBuild = true;
    doCheck = true;

    checkPhase = ''
      runHook preCheck
      python3 -m unittest test_validate_ban_dream_mmdb.py
      runHook postCheck
    '';

    installPhase = ''
      runHook preInstall
      install -Dm755 validate-ban-dream-mmdb.py "$out/bin/validate-ban-dream-mmdb"
      runHook postInstall
    '';

    meta = {
      description = "Validate BanDream MaxMind DB search tree, metadata, and reason identifiers";
      mainProgram = "validate-ban-dream-mmdb";
    };
  };
}
