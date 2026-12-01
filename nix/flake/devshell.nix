# Development shell combining Python/uv, Go, monitoring linters, sops,
# deploy-rs, system-manager, and documentation tooling.
{
  inputs,
  nixLib,
  ...
}:
{
  perSystem =
    {
      config,
      pkgs,
      lib,
      system,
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

          go

          pkgs.jq
          pkgs.nix-fast-build
          pkgs.nix-update
          pkgs.prometheus-alertmanager
          pkgs.prometheus-blackbox-exporter
          pkgs.prometheus.cli
          pkgs.shellcheck
          pkgs.sops
          inputs.deploy-rs.packages.${system}.default

          (pkgs.texliveSmall.withPackages (ps: [
            ps.latexmk
            ps.luatex
            ps.beamertheme-metropolis
            ps.pgfopts
            ps.fira
          ]))
        ]
        ++ lib.optionals pkgs.stdenv.hostPlatform.isLinux [
          inputs.system-manager.packages.${system}.default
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
