# Composable Caddy WAF plugin submodule (`github.com/sjtug/caddy-waf`).
{
  config,
  lib,
  pkgs,
  nixLib,
  ...
}:
let
  cfg = config.mirror;
  pCfg = cfg.caddy.plugins.waf;

  # Include an empty `blacklist/` mountpoint so the read-only WAF policy
  # bind mount can host the child bind mount for mutable host blacklists.
  wafPolicyDir = pkgs.runCommand "caddy-waf-policy" { } ''
    mkdir -p $out/blacklist
    ${lib.concatStringsSep "\n" (
      lib.mapAttrsToList (name: path: "cp ${path} $out/${lib.escapeShellArg name}") pCfg.ruleFiles
    )}
  '';

  emptyListFixture = pkgs.writeText "caddy-waf-empty-list" "";

  # Preserve deterministic ordering: follow explicit ruleFileOrder when provided,
  # otherwise sort keys alphabetically.
  orderedRuleNames =
    if pCfg.ruleFileOrder != null then
      pCfg.ruleFileOrder
    else
      lib.sort (a: b: a < b) (lib.attrNames pCfg.ruleFiles);

  wafNode = {
    name = "waf";
    children =
      map (name: "rule_file {$CADDY_WAF_DIR:caddy/waf}/${name}") orderedRuleNames
      ++ [
        "ip_blacklist_file {$CADDY_WAF_IP_BLACKLIST_FILE:caddy/waf/blacklist/crawler-ip-blacklist.txt}"
        "ip_whitelist_file {$CADDY_WAF_IP_WHITELIST_FILE:caddy/waf/blacklist/bandwidth-quota-whitelist.txt}"
        "dns_blacklist_file {$CADDY_WAF_DNS_BLACKLIST_FILE:caddy/waf/blacklist/dns-blacklist.txt}"
        "anomaly_threshold ${toString pCfg.anomalyThreshold}"
        "max_request_body_size ${toString pCfg.maxRequestBodySize}"
        "log_severity ${pCfg.logSeverity}"
      ]
      ++ lib.optional pCfg.logJson "log_json"
      ++ [ "log_path {$CADDY_WAF_LOG_PATH:${pCfg.logPath}}" ]
      ++ (
        if pCfg.logRoll.enable then
          [
            {
              name = "log_roll";
              children = [
                "size_mb ${toString pCfg.logRoll.sizeMb}"
                "keep ${toString pCfg.logRoll.keep}"
                "keep_days ${toString pCfg.logRoll.keepDays}"
                "compression ${pCfg.logRoll.compression}"
              ];
            }
          ]
        else
          [ "log_roll disabled" ]
      )
      ++ lib.optional pCfg.redactSensitiveData "redact_sensitive_data";
  };

  wafHook = [
    {
      priority = pCfg.priority;
      nodes = [ wafNode ];
    }
  ];
in
{
  options.mirror.caddy.plugins.waf = {
    enable = lib.mkEnableOption "Caddy WAF plugin" // {
      default = true;
    };

    priority = lib.mkOption {
      type = lib.types.int;
      default = 100;
      description = "Middleware & site-hook ordering priority (outermost runs first).";
    };

    ruleFiles = lib.mkOption {
      type = lib.types.attrsOf lib.types.path;
      default = {
        "general-policy.json" = nixLib.relativeToRoot "caddy/waf/general-policy.json";
        "crawler-policy.json" = nixLib.relativeToRoot "caddy/waf/crawler-policy.json";
      };
      defaultText = lib.literalExpression ''
        {
          "general-policy.json" = nixLib.relativeToRoot "caddy/waf/general-policy.json";
          "crawler-policy.json" = nixLib.relativeToRoot "caddy/waf/crawler-policy.json";
        }
      '';
      description = "Map of filename -> Nix path installed into /etc/caddy/waf and loaded as `rule_file`.";
    };

    ruleFileOrder = lib.mkOption {
      type = lib.types.nullOr (lib.types.listOf lib.types.str);
      default = [
        "general-policy.json"
        "crawler-policy.json"
      ];
      description = "Optional explicit load order for keys in `ruleFiles`.";
    };

    blacklistDir = lib.mkOption {
      type = lib.types.str;
      default = "${cfg.dataDir}/caddy/waf/blacklist";
      defaultText = lib.literalExpression ''"''${config.mirror.dataDir}/caddy/waf/blacklist"'';
      description = "Host directory holding mutable Caddy WAF blacklist/whitelist files.";
    };

    ipBlacklistFile = lib.mkOption {
      type = lib.types.str;
      default = "/etc/caddy/waf/blacklist/crawler-ip-blacklist.txt";
    };

    ipWhitelistFile = lib.mkOption {
      type = lib.types.str;
      default = "/etc/caddy/waf/blacklist/bandwidth-quota-whitelist.txt";
    };

    dnsBlacklistFile = lib.mkOption {
      type = lib.types.str;
      default = "/etc/caddy/waf/blacklist/dns-blacklist.txt";
    };

    logPath = lib.mkOption {
      type = lib.types.str;
      default = "/var/log/caddy/waf/waf.log";
    };

    anomalyThreshold = lib.mkOption {
      type = lib.types.int;
      default = 10;
    };

    maxRequestBodySize = lib.mkOption {
      type = lib.types.int;
      default = 1048576;
    };

    logSeverity = lib.mkOption {
      type = lib.types.str;
      default = "info";
    };

    logJson = lib.mkOption {
      type = lib.types.bool;
      default = true;
    };

    logRoll = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Whether to enable Caddy's built-in rolling file writer for the WAF log.";
      };

      sizeMb = lib.mkOption {
        type = lib.types.ints.positive;
        default = 100;
        description = "Maximum WAF log file size in MiB before rolling.";
      };

      keep = lib.mkOption {
        type = lib.types.ints.unsigned;
        default = 10;
        description = "Maximum number of rolled WAF log files to keep.";
      };

      keepDays = lib.mkOption {
        type = lib.types.ints.unsigned;
        default = 14;
        description = "Maximum age in days to retain rolled WAF log files.";
      };

      compression = lib.mkOption {
        type = lib.types.str;
        default = "gzip";
        description = "Compression format for rolled WAF log files (`gzip`, `zstd`, or `none`).";
      };
    };

    redactSensitiveData = lib.mkOption {
      type = lib.types.bool;
      default = true;
    };
  };

  config = lib.mkIf (cfg.enable && pCfg.enable) {
    systemd.tmpfiles.rules = [
      "d ${pCfg.blacklistDir} 0755 root root -"
      "d ${cfg.dataDir}/caddy/log/waf 0755 root root -"
    ];

    mirror.caddy = {
      requiredPlugins = [ "github.com/sjtug/caddy-waf" ];

      middlewareOrder = [
        {
          directive = "waf";
          priority = pCfg.priority;
          anchor = "redir";
        }
      ];

      siteHooks.beforeCommon = {
        http = wafHook;
        https = wafHook;
        subdomain = wafHook;
      };

      extraEnvironment = {
        CADDY_WAF_DIR = "/etc/caddy/waf";
        CADDY_WAF_IP_BLACKLIST_FILE = pCfg.ipBlacklistFile;
        CADDY_WAF_IP_WHITELIST_FILE = pCfg.ipWhitelistFile;
        CADDY_WAF_DNS_BLACKLIST_FILE = pCfg.dnsBlacklistFile;
      };

      extraVolumes = [
        "${wafPolicyDir}:/etc/caddy/waf:ro"
        "${pCfg.blacklistDir}:/etc/caddy/waf/blacklist:ro"
      ];

      validationEnv = {
        CADDY_WAF_DIR = "${wafPolicyDir}";
        CADDY_WAF_IP_BLACKLIST_FILE = "${emptyListFixture}";
        CADDY_WAF_IP_WHITELIST_FILE = "${emptyListFixture}";
        CADDY_WAF_DNS_BLACKLIST_FILE = "${emptyListFixture}";
        CADDY_WAF_LOG_PATH = "/tmp/caddy-waf-validation.log";
      };
    };
  };
}
