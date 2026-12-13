# Core Caddy reverse proxy & file server module with a composable plugin
# interface (structured Caddyfile AST global options & site hooks,
# priority-ordered middleware pipeline, runtime env/mounts, and build-time
# `caddy validate`).
{
  config,
  lib,
  pkgs,
  mirrorImages,
  mirrorPackages,
  nixLib,
  ...
}:
let
  cfg = config.mirror;
  cCfg = cfg.caddy;
  quadletCfg = config.virtualisation.quadlet;
  quadletLib = nixLib.quadlet { inherit lib pkgs; };
  nets = quadletCfg.networks;
  vols = quadletCfg.volumes;

  # Recursive Caddyfile AST node matching `caddy-gen/src/node.py`:
  # either a plain directive string or `{ name, children ? [], comment ? "" }`.
  caddyNodeType =
    let
      nodeSubmodule = lib.types.submodule {
        options = {
          name = lib.mkOption {
            type = lib.types.str;
            default = "";
            description = "Directive or block header (e.g. `waf`, `cerberus @cerberus`, `servers`).";
          };
          children = lib.mkOption {
            type = lib.types.listOf caddyNodeType;
            default = [ ];
            description = "Nested child directives or blocks.";
          };
          comment = lib.mkOption {
            type = lib.types.str;
            default = "";
            description = "Optional inline trailing comment.";
          };
        };
      };
    in
    lib.types.either lib.types.str nodeSubmodule;

  # Build chained `order <directive> before <prev>` lines per anchor.
  # Within each anchor group, sort descending by priority (deepest first), so
  # Caddy's sequential `order` mutations yield execution order ascending by
  # priority (lowest priority number runs outermost / first).
  middlewareOrderNodes =
    let
      byAnchor = lib.groupBy (entry: entry.anchor) cCfg.middlewareOrder;
      renderGroup =
        anchor: entries:
        let
          sorted = lib.sort (
            a: b: if a.priority != b.priority then a.priority > b.priority else a.directive < b.directive
          ) entries;
          step =
            acc: entry:
            let
              target = if acc.prev == null then anchor else acc.prev;
            in
            {
              prev = entry.directive;
              lines = acc.lines ++ [ "order ${entry.directive} before ${target}" ];
            };
        in
        (lib.foldl' step {
          prev = null;
          lines = [ ];
        } sorted).lines;
    in
    lib.concatLists (lib.mapAttrsToList renderGroup byAnchor);

  coreGlobalNodes = [
    "key_type ${cCfg.keyType}"
    "email ${cCfg.email}"
    "cert_issuer ${cCfg.certIssuer}"
    {
      name = "metrics";
      children = [ "per_host" ];
    }
    {
      name = "servers";
      children = [
        {
          name = "timeouts";
          children = [
            "read_body ${cCfg.timeouts.readBody}"
            "read_header ${cCfg.timeouts.readHeader}"
            "write ${cCfg.timeouts.write}"
            "idle ${cCfg.timeouts.idle}"
          ];
        }
      ];
    }
  ];

  sortedPluginGlobalNodes = lib.concatMap (entry: entry.nodes) (
    lib.sort (a: b: a.priority < b.priority) cCfg.globalOptions
  );

  sortHooks =
    hooks:
    map (h: {
      inherit (h) when nodes;
    }) (lib.sort (a: b: a.priority < b.priority) hooks);

  specJson = pkgs.writeText "caddy-spec-${cfg.site}.json" (
    builtins.toJSON (
      {
        site = cfg.site;
        site_order = cCfg.siteOrder;
        storage_container_dir = cfg.storage.containerDir;
        sites = lib.mapAttrs (_: s: {
          inherit (s) bases;
          config = "${s.config}";
        }) cCfg.sites;
        global_nodes = coreGlobalNodes ++ sortedPluginGlobalNodes ++ middlewareOrderNodes;
        site_hooks = {
          before_common = {
            http = sortHooks cCfg.siteHooks.beforeCommon.http;
            https = sortHooks cCfg.siteHooks.beforeCommon.https;
            subdomain = sortHooks cCfg.siteHooks.beforeCommon.subdomain;
          };
          after_common = {
            http = sortHooks cCfg.siteHooks.afterCommon.http;
            https = sortHooks cCfg.siteHooks.afterCommon.https;
            subdomain = sortHooks cCfg.siteHooks.afterCommon.subdomain;
          };
        };
        upstreams = {
          frontend = cCfg.upstreams.frontend;
          sisyphus = cCfg.upstreams.sisyphus;
          sisyphus_exporter = cCfg.upstreams.sisyphusExporter;
          node_exporter = cCfg.upstreams.nodeExporter;
          cadvisor = cCfg.upstreams.cadvisor;
          mirror_intel = cCfg.upstreams.mirrorIntel;
          vector = cCfg.upstreams.vector;
          rsync_gateway = cCfg.upstreams.rsyncGateway;
          git_backend = cCfg.upstreams.gitBackend;
          yadex = cCfg.upstreams.yadex;
        };
        extra_monitor_proxies = cCfg.extraMonitorProxies;
        root_file_server = cCfg.rootFileServer;
        http_root_file_server = cCfg.httpRootFileServer;
        extra_site_nodes = cCfg.extraSiteNodes;
        mirror_id_header = cCfg.mirrorIdHeader;
        container_paths = {
          mirrorz = cCfg.mirrorzContainerDir;
          well_known = cCfg.wellKnownContainerDir;
          access_log = cCfg.accessLogContainerPath;
          admin_address = cCfg.adminAddress;
        };
      }
      // lib.optionalAttrs (cfg.sisyphus.templatesFile != null) {
        templates = "${cfg.sisyphus.templatesFile}";
      }
    )
  );

  validationEnvAssignments = lib.concatStringsSep " " (
    lib.mapAttrsToList (k: v: "${k}=${lib.escapeShellArg v}") (
      {
        CADDY_LOG_PATH = "/tmp/caddy-access-validation.log";
      }
      // cCfg.validationEnv
    )
  );

  generatedBundle = pkgs.runCommand "caddy-generated-${cfg.site}" { } ''
    mkdir -p "$out"
    ${lib.getExe cCfg.generatorPackage} --spec ${specJson} -o "$out"
    ${pkgs.coreutils}/bin/env ${validationEnvAssignments} \
      ${lib.getExe cCfg.package} validate --adapter caddyfile --config "$out/Caddyfile"
  '';

  hookSubmodule = lib.types.submodule {
    options = {
      priority = lib.mkOption {
        type = lib.types.int;
        default = 500;
        description = "Ordering priority within the hook phase (lower runs earlier).";
      };
      when = lib.mkOption {
        type = lib.types.enum [
          "always"
          "has_direct_serve_paths"
          "direct_serve_subdomain"
        ];
        default = "always";
        description = "Condition controlling when this hook's nodes are emitted into the site block.";
      };
      nodes = lib.mkOption {
        type = lib.types.listOf caddyNodeType;
        default = [ ];
        description = "Structured Caddyfile AST nodes emitted when `when` matches (`__DIRECT_SERVE_PATHS__` is substituted recursively).";
      };
    };
  };

  hookPhaseOptions = {
    http = lib.mkOption {
      type = lib.types.listOf hookSubmodule;
      default = [ ];
    };
    https = lib.mkOption {
      type = lib.types.listOf hookSubmodule;
      default = [ ];
    };
    subdomain = lib.mkOption {
      type = lib.types.listOf hookSubmodule;
      default = [ ];
    };
  };
in
{
  imports = nixLib.scanPaths ./plugins;

  options.mirror.caddy = {
    package = lib.mkOption {
      type = lib.types.package;
      default = mirrorPackages.caddy;
      description = "Caddy binary package (with compiled plugins and `passthru.installedPlugins`) used for validation.";
    };

    generatorPackage = lib.mkOption {
      type = lib.types.package;
      default = mirrorPackages.caddy-gen;
      description = "Packaged caddy-gen CLI used to render Caddyfile and repository lists.";
    };

    sites = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            bases = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              description = "Public domain names served by this site.";
            };
            config = lib.mkOption {
              type = lib.types.path;
              description = "Path to this site's Sisyphus KDL catalog (`config.kdl`).";
            };
          };
        }
      );
      description = "All unified mirror sites participating in cross-site repo redirects/proxies.";
    };

    siteOrder = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = lib.sort builtins.lessThan (builtins.attrNames cCfg.sites);
      defaultText = lib.literalExpression "lib.sort builtins.lessThan (builtins.attrNames config.mirror.caddy.sites)";
      description = "Precedence order when resolving duplicate unified repo names across sites.";
    };

    keyType = lib.mkOption {
      type = lib.types.str;
      default = "rsa4096";
    };

    email = lib.mkOption {
      type = lib.types.str;
      default = "";
      description = "ACME contact email for Caddy TLS certificate issuance.";
    };

    certIssuer = lib.mkOption {
      type = lib.types.str;
      default = "acme";
    };

    mirrorIdHeader = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = "x-mirror-id";
      description = "Response header name advertising `mirror.site` (e.g. `x-mirror-id`, or `null` to omit).";
    };

    timeouts = {
      readBody = lib.mkOption {
        type = lib.types.str;
        default = "10s";
      };
      readHeader = lib.mkOption {
        type = lib.types.str;
        default = "5s";
      };
      write = lib.mkOption {
        type = lib.types.str;
        default = "600s";
      };
      idle = lib.mkOption {
        type = lib.types.str;
        default = "10m";
      };
    };

    upstreams = {
      frontend = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = if cfg.frontend.enable then "frontend:3000" else null;
        defaultText = lib.literalExpression ''if config.mirror.frontend.enable then "frontend:3000" else null'';
      };
      sisyphus = lib.mkOption {
        type = lib.types.str;
        default = "${cfg.sisyphus.hostBindAddress}:${toString cfg.sisyphus.apiPort}";
        defaultText = lib.literalExpression ''"''${config.mirror.sisyphus.hostBindAddress}:''${toString config.mirror.sisyphus.apiPort}"'';
      };
      sisyphusExporter = lib.mkOption {
        type = lib.types.str;
        default = "${cfg.sisyphus.hostBindAddress}:${toString cfg.sisyphus.exporterPort}";
        defaultText = lib.literalExpression ''"''${config.mirror.sisyphus.hostBindAddress}:''${toString config.mirror.sisyphus.exporterPort}"'';
      };
      nodeExporter = lib.mkOption {
        type = lib.types.str;
        default = "${cfg.networks.hostMonitorGateway}:${toString config.services.nodeExporter.port}";
        defaultText = lib.literalExpression ''"''${config.mirror.networks.hostMonitorGateway}:''${toString config.services.nodeExporter.port}"'';
      };
      cadvisor = lib.mkOption {
        type = lib.types.str;
        default = "cadvisor:8080";
      };
      mirrorIntel = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = if cfg.mirrorIntel.enable then "mirror-intel:8000" else null;
        defaultText = lib.literalExpression ''if config.mirror.mirrorIntel.enable then "mirror-intel:8000" else null'';
      };
      vector = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = if cfg.vector.enable then "vector:9598" else null;
        defaultText = lib.literalExpression ''if config.mirror.vector.enable then "vector:9598" else null'';
      };
      rsyncGateway = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default =
          if cfg.rsyncGateway.enable then "rsync-gateway:${toString cfg.rsyncGateway.port}" else null;
        defaultText = lib.literalExpression ''if config.mirror.rsyncGateway.enable then "rsync-gateway:''${toString config.mirror.rsyncGateway.port}" else null'';
      };
      gitBackend = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = if cfg.gitBackend.enable then "git-backend" else null;
        defaultText = lib.literalExpression ''if config.mirror.gitBackend.enable then "git-backend" else null'';
      };
      yadex = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = if cfg.yadex.enable then "yadex:${toString cfg.yadex.port}" else null;
        defaultText = lib.literalExpression ''if config.mirror.yadex.enable then "yadex:''${toString config.mirror.yadex.port}" else null'';
      };
    };

    rootFileServer = lib.mkEnableOption "serve mirror.storage.containerDir with file_server browse at / instead of reverse-proxying to frontend";

    httpRootFileServer = lib.mkEnableOption "serve mirror.storage.containerDir over plain HTTP at / instead of redirecting unmatched HTTP requests to HTTPS";

    redirectHttpBrowsersToHttps = {
      enable = lib.mkEnableOption "redirect browser User-Agents on plain HTTP to HTTPS" // {
        default = true;
      };

      priority = lib.mkOption {
        type = lib.types.int;
        default = 400;
        description = "Site-hook ordering priority in `siteHooks.afterCommon.http`.";
      };

      userAgents = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [
          "*Mozilla*"
          "*Opera*"
        ];
        description = "Caddy `header User-Agent` glob patterns redirected from plain HTTP to HTTPS (leaving non-browser package managers/CLI clients on HTTP for `no_redir_http` repos).";
      };

      excludePaths = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ "/.well-known/*" ];
        description = "Path globs exempted from browser HTTP-to-HTTPS redirection (e.g. ACME HTTP-01 challenges).";
      };
    };

    extraSiteNodes = lib.mkOption {
      type = lib.types.listOf caddyNodeType;
      default = [ ];
      description = "Additional Caddyfile AST nodes appended to each primary HTTP/HTTPS site block.";
    };

    extraMonitorProxies = lib.mkOption {
      type = lib.types.listOf (
        lib.types.submodule {
          options = {
            prefix = lib.mkOption { type = lib.types.str; };
            target = lib.mkOption { type = lib.types.str; };
          };
        }
      );
      default = [ ];
      description = "Additional authenticated `/monitor/*` reverse proxies contributed per host or by optional service modules.";
    };

    memoryMax = lib.mkOption {
      type = lib.types.str;
      default = "40G";
    };

    goMemLimit = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
    };

    dataDir = lib.mkOption {
      type = lib.types.str;
      default = "${cfg.dataDir}/caddy/data";
      defaultText = lib.literalExpression ''"''${config.mirror.dataDir}/caddy/data"'';
      description = "Host directory mounted at `/data` in Caddy (ACME certificates, bandwidth-quota DB).";
    };

    configDir = lib.mkOption {
      type = lib.types.str;
      default = "${cfg.dataDir}/caddy/config";
      defaultText = lib.literalExpression ''"''${config.mirror.dataDir}/caddy/config"'';
      description = "Host directory mounted at `/config` in Caddy.";
    };

    logDir = lib.mkOption {
      type = lib.types.str;
      default = "${cfg.dataDir}/caddy/log";
      defaultText = lib.literalExpression ''"''${config.mirror.dataDir}/caddy/log"'';
      description = "Host directory mounted at `/var/log/caddy` in Caddy and edge Vector.";
    };

    accessLogContainerPath = lib.mkOption {
      type = lib.types.str;
      default = "/var/log/caddy/mirrorz/access.log";
      description = "Container path written by Caddy HTTP access logs (`CADDY_LOG_PATH`).";
    };

    accessLogHostGlob = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      default = "${cCfg.logDir}/mirrorz/access*.log";
      description = "Host glob matching Caddy HTTP access logs for `mirror-log-shipper`.";
    };

    wafLogHostGlob = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      default = "${cCfg.logDir}/waf/*.log";
      description = "Host glob matching Caddy WAF logs for `mirror-log-shipper`.";
    };

    blacklistDir = lib.mkOption {
      type = lib.types.str;
      default = "${cfg.dataDir}/caddy/waf/blacklist";
      defaultText = lib.literalExpression ''"''${config.mirror.dataDir}/caddy/waf/blacklist"'';
      description = "Host directory holding mutable Caddy WAF & bandwidth_quota IP/DNS lists.";
    };

    blacklistContainerDir = lib.mkOption {
      type = lib.types.str;
      default = "/etc/caddy/waf/blacklist";
      description = "Container mountpoint for mutable Caddy WAF & bandwidth_quota IP/DNS lists.";
    };

    mirrorzContainerDir = lib.mkOption {
      type = lib.types.str;
      default = "/var/www/mirrorz";
      description = "Container mountpoint for the shared `mirrorz` volume served at `/mirrorz/*`.";
    };

    wellKnownDir = lib.mkOption {
      type = lib.types.str;
      default = "${cfg.dataDir}/caddy/well-known";
      defaultText = lib.literalExpression ''"''${config.mirror.dataDir}/caddy/well-known"'';
      description = "Host directory served at `/.well-known/*` (editable directly on the server without redeploying).";
    };

    wellKnownContainerDir = lib.mkOption {
      type = lib.types.str;
      default = "/var/www/.well-known";
      description = "Container mountpoint for `wellKnownDir` served at `/.well-known/*`.";
    };

    adminAddress = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1:2019";
      description = "Caddy admin API address proxied behind `/monitor/caddy/metrics`.";
    };

    environmentFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Optional host path to an environment file loaded into Caddy (e.g. basicauth hashes, ACME DNS credentials).";
    };

    extraVolumes = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
    };

    extraEnvironment = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
    };

    # --- Composable plugin extension interface ---
    requiredPlugins = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Caddy Go plugin module paths required by enabled plugin submodules.";
    };

    globalOptions = lib.mkOption {
      type = lib.types.listOf (
        lib.types.submodule {
          options = {
            priority = lib.mkOption {
              type = lib.types.int;
              default = 500;
            };
            nodes = lib.mkOption {
              type = lib.types.listOf caddyNodeType;
              default = [ ];
            };
          };
        }
      );
      default = [ ];
      description = "Structured Caddyfile AST nodes contributed to Caddy's global `{ ... }` section.";
    };

    middlewareOrder = lib.mkOption {
      type = lib.types.listOf (
        lib.types.submodule {
          options = {
            directive = lib.mkOption {
              type = lib.types.str;
              description = "Caddy HTTP handler directive name (e.g. waf, bandwidth_quota, cerberus).";
            };
            priority = lib.mkOption {
              type = lib.types.int;
              description = "Execution order priority before `anchor` (lower runs outermost / first).";
            };
            anchor = lib.mkOption {
              type = lib.types.str;
              default = "redir";
              description = "Built-in Caddy directive before which this middleware chain is anchored.";
            };
          };
        }
      );
      default = [ ];
      description = "Priority-ordered middleware entries compiled into chained `order <x> before <y>` lines.";
    };

    siteHooks = {
      beforeCommon = hookPhaseOptions;
      afterCommon = hookPhaseOptions;
    };

    validationEnv = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      description = "Environment variables supplied during offline `caddy validate` at build time.";
    };

    # --- Read-only generated artifacts ---
    generated = {
      bundle = lib.mkOption {
        type = lib.types.package;
        readOnly = true;
        default = generatedBundle;
        description = "Derivation containing validated Caddyfile, repositories.csv, and local-repositories.txt.";
      };
      caddyfile = lib.mkOption {
        type = lib.types.path;
        readOnly = true;
        default = "${generatedBundle}/Caddyfile";
      };
      repositoriesCsv = lib.mkOption {
        type = lib.types.path;
        readOnly = true;
        default = "${generatedBundle}/repositories.csv";
      };
      localRepositoriesTxt = lib.mkOption {
        type = lib.types.path;
        readOnly = true;
        default = "${generatedBundle}/local-repositories.txt";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    mirror.caddy.siteHooks.afterCommon.http =
      lib.mkIf
        (cCfg.redirectHttpBrowsersToHttps.enable && cCfg.redirectHttpBrowsersToHttps.userAgents != [ ])
        [
          {
            priority = cCfg.redirectHttpBrowsersToHttps.priority;
            nodes = [
              {
                name = "@http_browser_ua";
                children =
                  lib.optional (cCfg.redirectHttpBrowsersToHttps.excludePaths != [ ]) (
                    "not path ${lib.concatStringsSep " " cCfg.redirectHttpBrowsersToHttps.excludePaths}"
                  )
                  ++ map (ua: "header User-Agent ${ua}") cCfg.redirectHttpBrowsersToHttps.userAgents;
              }
              "redir @http_browser_ua https://{host}{uri} 308"
            ];
          }
        ];

    assertions =
      let
        installed = cCfg.package.installedPlugins or [ ];
      in
      [
        {
          assertion =
            cCfg.sites ? ${cfg.site} && lib.sort builtins.lessThan cCfg.siteOrder == lib.attrNames cCfg.sites;
          message = "mirror.caddy.siteOrder must list every site exactly once, including the local site.";
        }
        {
          assertion = cCfg.certIssuer != "acme" || cCfg.email != "";
          message = "mirror.caddy.email must be set when mirror.caddy.certIssuer is 'acme'.";
        }
      ]
      ++ map (plugin: {
        assertion = lib.elem plugin installed;
        message = ''
          Caddy plugin '${plugin}' is required by an enabled mirror.caddy.plugins submodule,
          but is not compiled into mirror.caddy.package (installed: ${lib.concatStringsSep ", " installed}).
        '';
      }) (lib.unique cCfg.requiredPlugins);

    systemd.tmpfiles.rules = [
      "d ${cfg.dataDir}/caddy 0755 root root -"
      "d ${cCfg.dataDir} 0755 root root -"
      "d ${cCfg.configDir} 0755 root root -"
      "d ${cCfg.logDir} 0755 root root -"
      "d ${cCfg.wellKnownDir} 0755 root root -"
    ]
    ++ lib.optional (
      cCfg.plugins.waf.enable || cCfg.plugins.bandwidthQuota.enable
    ) "d ${cCfg.blacklistDir} 0755 root root -";

    virtualisation.quadlet.containers.caddy =
      lib.recursiveUpdate (quadletLib.withNix2ContainerImage quadletCfg.podman mirrorImages.caddy)
        {
          unitConfig = lib.optionalAttrs (config.runtimeFiles.readyUnits != [ ]) {
            After = config.runtimeFiles.readyUnits;
            Wants = config.runtimeFiles.readyUnits;
          };
          containerConfig = {
            ContainerName = "${cfg.site}-caddy";
            Exec = "caddy run --config /etc/caddy/Caddyfile --adapter caddyfile";
            Network = [
              nets.ipv6-service-net.ref
              nets.monitor-net.ref
              nets.host-monitor-net.ref
            ];
            NetworkAlias = [ "caddy" ];
            Environment = {
              CADDY_LOG_PATH = cCfg.accessLogContainerPath;
            }
            // lib.optionalAttrs (cCfg.goMemLimit != null) {
              GOMEMLIMIT = cCfg.goMemLimit;
            }
            // cCfg.extraEnvironment;
            Volume = [
              "${cCfg.dataDir}:/data"
              "${cCfg.configDir}:/config"
              "${cCfg.logDir}:/var/log/caddy"
              "${vols.mirrorz.ref}:${cCfg.mirrorzContainerDir}:ro"
              "${cCfg.generated.caddyfile}:/etc/caddy/Caddyfile:ro"
              "${cCfg.wellKnownDir}:${cCfg.wellKnownContainerDir}:ro"
              "${cfg.storage.hostDir}:${cfg.storage.containerDir}:ro"
            ]
            ++ cCfg.extraVolumes
            ++ lib.optional (
              cCfg.plugins.waf.enable || cCfg.plugins.bandwidthQuota.enable
            ) "${cCfg.blacklistDir}:${cCfg.blacklistContainerDir}:ro";
            PublishPort = [
              "80:80"
              "443:443"
            ];
            HealthCmd = "curl -f http://localhost || exit 1";
            HealthInterval = "1m30s";
            HealthTimeout = "10s";
            HealthRetries = 3;
            HealthStartPeriod = "40s";
            Ulimit = quadletLib.defaultUlimits;
            LogDriver = "journald";
          }
          // lib.optionalAttrs (cCfg.environmentFile != null) {
            EnvironmentFile = [ cCfg.environmentFile ];
          };
          serviceConfig = {
            Restart = "always";
          }
          // quadletLib.mkMemLimits { memoryMax = cCfg.memoryMax; };
        };
  };
}
