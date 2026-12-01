# Treefmt formatters and pre-commit / git-hooks configuration.
{
  perSystem =
    {
      config,
      pkgs,
      lib,
      sisyphusTooling,
      ...
    }:
    let
      caddyValidate =
        caddyfile:
        lib.concatStringsSep " " [
          "${pkgs.coreutils}/bin/env"
          "CADDY_WAF_IP_BLACKLIST_FILE=caddy/waf/crawler-ip-blacklist.txt.example"
          "CADDY_WAF_IP_WHITELIST_FILE=caddy/waf/bandwidth-quota-whitelist.txt.example"
          "CADDY_WAF_DNS_BLACKLIST_FILE=caddy/waf/dns-blacklist.txt.example"
          "CADDY_WAF_LOG_PATH=/tmp/caddy-waf-validation.log"
          "CADDY_BANDWIDTH_QUOTA_WHITELIST_FILE=caddy/waf/bandwidth-quota-whitelist.txt.example"
          "CADDY_BANDWIDTH_QUOTA_DB=/tmp/caddy-bandwidth-quota-validation.db"
          "${lib.getExe config.packages.caddy}"
          "validate --adapter caddyfile --config ${caddyfile}"
        ];
    in
    {
      treefmt = {
        projectRootFile = ".git/config";
        settings.global.excludes = [
          "**/*.sops"
          "**/*.sops.*"
        ];

        programs = {
          autocorrect.enable = true;
          dockerfmt.enable = true;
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
          caddy-verify-config-local = {
            enable = true;
            name = "Caddyfile.local validated by Caddy server";
            entry = caddyValidate "caddy/Caddyfile.local";
            language = "system";
            pass_filenames = false;
            files = "^(caddy/(Caddyfile\\.local|waf/.*)|flake\\.nix$)";
          };
          caddy-gen-local = {
            enable = true;
            name = "Caddyfile.local up-to-date";
            entry = "${sisyphusTooling.virtualenv-dev}/bin/python3 caddy-gen/src/caddy-gen.py -i ./sisyphus -o ./caddy --site local --fail-on-change";
            language = "system";
            pass_filenames = false;
            files = "^(sisyphus/config\\.local\\.toml|caddy-gen/src/)";
          };
        };
      };
    };
}
