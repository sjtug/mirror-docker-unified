# Treefmt formatters and pre-commit / git-hooks configuration.
{
  perSystem =
    {
      pkgs,
      ...
    }:
    {
      treefmt = {
        settings.excludes = [
          "**/*.sops"
          "**/*.sops.*"
        ];

        programs = {
          autocorrect.enable = true;
          gofumpt.enable = true;
          goimports.enable = true;
          nixfmt.enable = true;
          prettier.enable = true;
          ruff-check.enable = true;
          ruff-format.enable = true;
          taplo.enable = true;
          zizmor.enable = true;
        };
      };

      pre-commit.settings = {
        package = pkgs.prek;
        configPath = ".pre-commit-config.flake.yaml";
        hooks = {
          treefmt.enable = true;
        };
      };
    };
}
