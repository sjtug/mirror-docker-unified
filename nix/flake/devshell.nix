# Development shell combining Python/uv, Go, monitoring linters, sops,
# deploy-rs, system-manager, and documentation tooling.
{
  nixLib,
  ...
}:
{
  perSystem =
    {
      config,
      pkgs,
      lib,
      inputs',
      sisyphusTooling,
      ...
    }:
    let
      goVersion = lib.versions.majorMinor (lib.fileContents (nixLib.relativeToRoot ".go-version"));
      go = pkgs."go_${lib.replaceString "." "_" goVersion}";
    in
    {
      devShells.default = pkgs.mkShellNoCC {
        inputsFrom = [
          config.treefmt.build.devShell
          config.pre-commit.devShell
        ];

        strictDeps = true;

        nativeBuildInputs = [
          pkgs.uv
          sisyphusTooling.virtualenv-dev
          sisyphusTooling.mirrorPkgs.sisyphus

          go

          pkgs.jq
          pkgs.nix-fast-build
          pkgs.nix-update
          pkgs.prometheus-alertmanager
          pkgs.prometheus-blackbox-exporter
          pkgs.prometheus.cli
          pkgs.shellcheck
          pkgs.sops
          inputs'.deploy-rs.packages.default
        ]
        ++ lib.optional (
          (sisyphusTooling.mirrorPkgs.sisyphus-lsp or null) != null
        ) sisyphusTooling.mirrorPkgs.sisyphus-lsp
        ++ lib.optionals pkgs.stdenv.hostPlatform.isLinux [
          inputs'.system-manager.packages.default
        ];

        env = {
          UV_NO_SYNC = "1";
          UV_PYTHON = sisyphusTooling.editablePythonSet.python.interpreter;
          UV_PYTHON_DOWNLOADS = "never";
        };

        shellHook = ''
          unset PYTHONPATH
          export REPO_ROOT=$(git rev-parse --show-toplevel)
        '';
      };
    };
}
