# Composable Caddy bandwidth_quota plugin submodule (`github.com/sjtug/caddy-waf`).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.mirror;
  pCfg = cfg.caddy.plugins.bandwidthQuota;

  emptyListFixture = pkgs.writeText "caddy-bandwidth-quota-empty-whitelist" "";

  rotationNodes = lib.optional pCfg.rotation.enable {
    name = "rotation ${pCfg.rotation.strategy}";
    children = [
      "interval ${pCfg.rotation.interval}"
    ]
    ++ lib.optionals (pCfg.rotation.strategy == "backup") [
      "directory ${pCfg.rotation.directory}"
      "keep ${toString pCfg.rotation.keep}"
      "compression ${pCfg.rotation.compression}"
    ];
  };

  quotaNode = {
    name = "bandwidth_quota @bandwidth_quota_download";
    children = [
      "state_path {$CADDY_BANDWIDTH_QUOTA_DB:${pCfg.statePath}}"
      "whitelist_file {$CADDY_BANDWIDTH_QUOTA_WHITELIST_FILE:${pCfg.whitelistFile}}"
      "ipv4_prefix ${toString pCfg.ipv4Prefix}"
      "ipv6_prefix ${toString pCfg.ipv6Prefix}"
    ]
    ++ map (w: "window ${w.duration} ${w.limit}") pCfg.windows
    ++ rotationNodes;
  };

  mainSiteHook = [
    {
      priority = pCfg.priority;
      when = "has_direct_serve_paths";
      nodes = [
        {
          name = "@bandwidth_quota_download";
          children = [
            "method GET"
            "path __DIRECT_SERVE_PATHS__"
          ];
        }
        quotaNode
      ];
    }
  ];
in
{
  options.mirror.caddy.plugins.bandwidthQuota = {
    enable = lib.mkEnableOption "Caddy bandwidth_quota plugin" // {
      default = true;
    };

    priority = lib.mkOption {
      type = lib.types.int;
      default = 200;
      description = "Middleware & site-hook ordering priority (between waf=100 and cerberus=300).";
    };

    statePath = lib.mkOption {
      type = lib.types.str;
      default = "/data/bandwidth-quota.db";
    };

    whitelistFile = lib.mkOption {
      type = lib.types.str;
      default = "${cfg.caddy.blacklistContainerDir}/bandwidth-quota-whitelist.txt";
      defaultText = lib.literalExpression ''"''${config.mirror.caddy.blacklistContainerDir}/bandwidth-quota-whitelist.txt"'';
    };

    ipv4Prefix = lib.mkOption {
      type = lib.types.int;
      default = 24;
    };

    ipv6Prefix = lib.mkOption {
      type = lib.types.int;
      default = 64;
    };

    windows = lib.mkOption {
      type = lib.types.listOf (
        lib.types.submodule {
          options = {
            duration = lib.mkOption { type = lib.types.str; };
            limit = lib.mkOption { type = lib.types.str; };
          };
        }
      );
      default = [
        {
          duration = "5h";
          limit = "30GiB";
        }
        {
          duration = "168h";
          limit = "150GiB";
        }
        {
          duration = "720h";
          limit = "500GiB";
        }
      ];
    };

    rotation = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Whether to emit periodic bandwidth quota DB rotation configuration.";
      };

      strategy = lib.mkOption {
        type = lib.types.enum [
          "backup"
          "delete"
        ];
        default = "backup";
        description = "Rotation strategy for bandwidth-quota.db (`backup` or `delete`).";
      };

      interval = lib.mkOption {
        type = lib.types.str;
        default = "24h";
        description = "How often bandwidth-quota.db is rotated/compacted.";
      };

      directory = lib.mkOption {
        type = lib.types.str;
        default = "/data/bandwidth-quota-backups";
        description = "Container path where rotated bandwidth-quota.db backups are stored.";
      };

      keep = lib.mkOption {
        type = lib.types.ints.positive;
        default = 3;
        description = "Number of rotated backup archives to retain.";
      };

      compression = lib.mkOption {
        type = lib.types.str;
        default = "zstd:3";
        description = "Compression codec for rotated backups (e.g. `zstd:3`, `gzip`, `none`).";
      };
    };
  };

  config = lib.mkIf (cfg.enable && pCfg.enable) {
    mirror.caddy = {
      requiredPlugins = [ "github.com/sjtug/caddy-waf" ];

      middlewareOrder = [
        {
          directive = "bandwidth_quota";
          priority = pCfg.priority;
          anchor = "redir";
        }
      ];

      siteHooks.beforeCommon = {
        http = mainSiteHook;
        https = mainSiteHook;
        subdomain = [
          {
            priority = pCfg.priority;
            when = "direct_serve_subdomain";
            nodes = [
              {
                name = "@bandwidth_quota_download";
                children = [ "method GET" ];
              }
              quotaNode
            ];
          }
        ];
      };

      extraEnvironment = {
        CADDY_BANDWIDTH_QUOTA_DB = pCfg.statePath;
        CADDY_BANDWIDTH_QUOTA_WHITELIST_FILE = pCfg.whitelistFile;
      };

      validationEnv = {
        CADDY_BANDWIDTH_QUOTA_DB = "/tmp/caddy-bandwidth-quota-validation.db";
        CADDY_BANDWIDTH_QUOTA_WHITELIST_FILE = "${emptyListFixture}";
      };
    };
  };
}
