# Composable Caddy Cerberus PoW challenge plugin submodule (`github.com/sjtug/cerberus`).
{
  config,
  lib,
  ...
}:
let
  cfg = config.mirror;
  pCfg = cfg.caddy.plugins.cerberus;

  globalNode = {
    name = "cerberus";
    children = [
      "difficulty ${toString pCfg.difficulty}"
      "max_pending ${toString pCfg.maxPending}"
      "access_per_approval ${toString pCfg.accessPerApproval}"
      "block_ttl ${pCfg.blockTtl}"
      "pending_ttl ${pCfg.pendingTtl}"
      "approval_ttl ${pCfg.approvalTtl}"
      "max_mem_usage ${pCfg.maxMemUsage}"
      "cookie_name ${pCfg.cookieName}"
      "header_name ${pCfg.headerName}"
      "mail ${pCfg.mail}"
      "prefix_cfg ${pCfg.prefixCfg}"
    ];
  };

  excludeDirectives = lib.optional (
    pCfg.excludePaths != [ ]
  ) "not path ${lib.concatStringsSep " " pCfg.excludePaths}";
  matchConditions = [
    "path_regexp ${pCfg.largeFileRegex}"
  ]
  ++ map (ua: "header User-Agent ${ua}") pCfg.userAgents
  ++ map (cidr: "not remote_ip ${cidr}") pCfg.exemptRemoteIps;

  cerberusSiteNodes = [
    {
      name = "handle_path ${pCfg.baseUrl}/*";
      children = [ "cerberus_endpoint" ];
    }
    {
      name = "@cerberus";
      children = excludeDirectives ++ matchConditions;
    }
    {
      name = "@except_cerberus_endpoint";
      children = [
        "not path ${pCfg.baseUrl}/*"
      ]
      ++ excludeDirectives
      ++ [
        {
          name = "not";
          children = matchConditions;
        }
      ];
    }
    {
      name = "cerberus @except_cerberus_endpoint";
      children = [
        "base_url ${pCfg.baseUrl}"
        "block_only"
      ];
    }
    {
      name = "cerberus @cerberus";
      children = [ "base_url ${pCfg.baseUrl}" ];
    }
  ];

  cerberusHook = [
    {
      priority = pCfg.priority;
      nodes = cerberusSiteNodes;
    }
  ];
in
{
  options.mirror.caddy.plugins.cerberus = {
    enable = lib.mkEnableOption "Caddy Cerberus PoW challenge plugin" // {
      default = true;
    };

    priority = lib.mkOption {
      type = lib.types.int;
      default = 300;
      description = "Middleware & site-hook ordering priority (closest to `redir` anchor).";
    };

    difficulty = lib.mkOption {
      type = lib.types.int;
      default = 14;
    };

    maxPending = lib.mkOption {
      type = lib.types.int;
      default = 16;
    };

    accessPerApproval = lib.mkOption {
      type = lib.types.int;
      default = 8;
    };

    blockTtl = lib.mkOption {
      type = lib.types.str;
      default = "12h";
    };

    pendingTtl = lib.mkOption {
      type = lib.types.str;
      default = "10m";
    };

    approvalTtl = lib.mkOption {
      type = lib.types.str;
      default = "12h";
    };

    maxMemUsage = lib.mkOption {
      type = lib.types.str;
      default = "4GiB";
    };

    cookieName = lib.mkOption {
      type = lib.types.str;
      default = "cerberus-clearance";
    };

    headerName = lib.mkOption {
      type = lib.types.str;
      default = "Cerberus-Sec";
    };

    mail = lib.mkOption {
      type = lib.types.str;
      default = "sjtug-mirror-maintainers@googlegroups.com";
    };

    prefixCfg = lib.mkOption {
      type = lib.types.str;
      default = "32 64";
    };

    baseUrl = lib.mkOption {
      type = lib.types.str;
      default = "/.cerberus";
    };

    excludePaths = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
    };

    largeFileRegex = lib.mkOption {
      type = lib.types.str;
      default = ''\.(?:iso|exe|dmg|run|zip|tar|tgz|txz|raw|img|ova|vhd|grd|qcow2|7z)(?:\.gz|\.xz)?$'';
    };

    userAgents = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "*Mozilla*"
        "*Opera*"
        "*Go-http-client*"
        "*web*spider*"
      ];
    };

    exemptRemoteIps = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "10.0.0.0/8" ];
    };
  };

  config = lib.mkIf (cfg.enable && pCfg.enable) {
    mirror.caddy = {
      requiredPlugins = [ "github.com/sjtug/cerberus" ];

      globalOptions = [
        {
          priority = pCfg.priority;
          nodes = [ globalNode ];
        }
      ];

      middlewareOrder = [
        {
          directive = "cerberus";
          priority = pCfg.priority;
          anchor = "redir";
        }
      ];

      siteHooks.afterCommon = {
        http = cerberusHook;
        https = cerberusHook;
      };
    };
  };
}
