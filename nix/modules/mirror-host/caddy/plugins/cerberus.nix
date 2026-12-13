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

  # When plain-HTTP browser UAs are unconditionally redirected to HTTPS, exclude
  # those UAs from the HTTP `@cerberus` challenge matcher so `cerberus` (ordered
  # before `redir`) lets `redir @http_browser_ua` send browsers to HTTPS (where
  # WebCrypto `crypto.subtle` works and HTTPS Cerberus challenges them), while
  # `block_only` still rejects already-blocked IPs and non-browser bots remain
  # challenged on HTTP.
  httpUserAgents =
    if cfg.caddy.redirectHttpBrowsersToHttps.enable then
      lib.subtractLists cfg.caddy.redirectHttpBrowsersToHttps.userAgents pCfg.userAgents
    else
      pCfg.userAgents;

  mkCerberusSiteNodes =
    userAgents:
    let
      matchConditions = [
        "path_regexp ${pCfg.largeFileRegex}"
      ]
      ++ map (ua: "header User-Agent ${ua}") userAgents
      ++ map (cidr: "not remote_ip ${cidr}") pCfg.exemptRemoteIps;
    in
    [
      {
        name = "handle_path ${pCfg.baseUrl}/*";
        children = [ "cerberus_endpoint" ];
      }
    ]
    ++ lib.optionals (userAgents != [ ]) [
      {
        name = "@cerberus";
        children = excludeDirectives ++ matchConditions;
      }
    ]
    ++ [
      {
        name = "@except_cerberus_endpoint";
        children = [
          "not path ${pCfg.baseUrl}/*"
        ]
        ++ excludeDirectives
        ++ lib.optionals (userAgents != [ ]) [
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
    ]
    ++ lib.optionals (userAgents != [ ]) [
      {
        name = "cerberus @cerberus";
        children = [ "base_url ${pCfg.baseUrl}" ];
      }
    ];

  mkCerberusHook = userAgents: [
    {
      priority = pCfg.priority;
      nodes = mkCerberusSiteNodes userAgents;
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
      default = cfg.caddy.email;
      defaultText = lib.literalExpression "config.mirror.caddy.email";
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
      default = ''\.(?:iso|exe|dmg|run|zip|tar|tgz|txz|tbz2|tzst|raw|img|ova|vhd|grd|qcow2|7z|deb|udeb|ddeb|rpm|drpm|apk|ipk|xbps)(?:\.(?:gz|xz|bz2|zst|lz|lzma))?$'';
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
      default = [ ];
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
        http = mkCerberusHook httpUserAgents;
        https = mkCerberusHook pCfg.userAgents;
      };
    };
  };
}
