# Parameterized system-manager + Quadlet module for mirror hosts.
{
  config,
  lib,
  nixLib,
  ...
}:
let
  cfg = config.mirror;
in
{
  imports = nixLib.scanPaths ./.;

  options.mirror = {
    enable = lib.mkEnableOption "SJTUG mirror host stack";

    site = lib.mkOption {
      type = lib.types.strMatching "[a-z0-9][a-z0-9-]*";
      description = "Mirror site identifier (lowercase ASCII slug).";
    };

    hostLabel = lib.mkOption {
      type = lib.types.str;
      default = "mirror-${cfg.site}";
      defaultText = lib.literalExpression ''"mirror-''${config.mirror.site}"'';
      description = "Canonical host label emitted in metrics and centralized logs.";
    };

    domain = lib.mkOption {
      type = lib.types.str;
      description = "Primary public domain (used for MIRROR_CLONE_SITE and mirror-intel base_url).";
    };

    dataDir = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/mirror";
      description = "Host root directory for mutable runtime state (caddy, well-known, sisyphus, vector).";
    };

    mirrorzTlsDir = lib.mkOption {
      type = lib.types.str;
      default = "/etc/mirrorz/vector/tls";
      description = "Host directory holding shared mirrorz-log / BanDream mTLS client credentials (ca.crt, client.crt, client.key) when `mirror.mirrorzTls` is not set.";
    };

    mirrorzTls = {
      caFile = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Optional runtime host path to the mirrorz-log / BanDream mTLS CA certificate (overrides `<mirrorzTlsDir>/ca.crt` when all three files are set).";
      };
      certFile = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Optional runtime host path to the mirrorz-log / BanDream mTLS client certificate.";
      };
      keyFile = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Optional runtime host path to the mirrorz-log / BanDream mTLS client private key.";
      };
    };

    journald = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Write /etc/systemd/journald.conf.d/10-mirror-limits.conf to cap journald usage and suppress rsyslog duplication.";
      };
      storage = lib.mkOption {
        type = lib.types.nullOr (
          lib.types.enum [
            "volatile"
            "persistent"
            "auto"
            "none"
          ]
        );
        default = null;
        description = "Optional journald `Storage=` setting (e.g. `volatile` on hosts with small root disks).";
      };
      forwardToSyslog = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Whether journald forwards mirror container logs to rsyslog.";
      };
      systemMaxUse = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = "2G";
        description = "Optional `SystemMaxUse=` cap for persistent journald storage.";
      };
      runtimeMaxUse = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Optional `RuntimeMaxUse=` cap for volatile journald storage.";
      };
    };

    storage = {
      hostDir = lib.mkOption {
        type = lib.types.str;
        description = "Host directory containing mirrored repository directories.";
      };
      containerDir = lib.mkOption {
        type = lib.types.str;
        default = "/srv/mirror";
        description = "Mountpoint inside caddy/sisyphus/rsyncd containers for mirrored repositories.";
      };
      mountpoint = lib.mkOption {
        type = lib.types.str;
        default = cfg.storage.hostDir;
        defaultText = lib.literalExpression "config.mirror.storage.hostDir";
        description = "Host filesystem mountpoint backing mirrored storage (may be a parent of hostDir).";
      };
      s3 = {
        name = lib.mkOption {
          type = lib.types.str;
          default = "S3";
          description = "Display name of the S3-compatible object storage backend.";
        };
        bucket = lib.mkOption {
          type = lib.types.str;
          default = "";
          description = "Shared S3 bucket name for mirror-intel, rsync-gateway, and S3 backfill.";
        };
        endpoint = lib.mkOption {
          type = lib.types.str;
          default = "";
          description = "Shared S3 API endpoint URL.";
        };
        websiteEndpoint = lib.mkOption {
          type = lib.types.str;
          default = cfg.storage.s3.endpoint;
          defaultText = lib.literalExpression "config.mirror.storage.s3.endpoint";
          description = "Public S3 website/object redirect endpoint URL.";
        };
        environmentFile = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Optional runtime host path to a dotenv file containing S3 credentials (`AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`).";
        };
      };
    };

    gaiConf = lib.mkOption {
      type = lib.types.path;
      default = nixLib.relativeToRoot "common/gai.conf";
      defaultText = lib.literalExpression ''nixLib.relativeToRoot "common/gai.conf"'';
      description = "Path to gai.conf mounted into sisyphus and mirror-intel containers.";
    };

    extraHosts = lib.mkOption {
      type = lib.types.attrsOf (lib.types.listOf lib.types.str);
      default = { };
      description = ''
        Declarative hostname -> IP address list injected via Quadlet `AddHost=`
        into egress-facing mirror containers (`sisyphus-sync@.service`, `mirror-intel`)
        and merged into `services.mihomo.extraHosts` when mihomo is enabled.
      '';
    };

    proxyBypassHosts = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = lib.unique (
        [
          "localhost"
          "127.0.0.1"
          "::1"
        ]
        ++ lib.sort (a: b: a < b) (builtins.attrNames cfg.extraHosts)
      );
      defaultText = lib.literalExpression ''
        [ "localhost" "127.0.0.1" "::1" ] ++ builtins.attrNames config.mirror.extraHosts
      '';
      description = ''
        Hostnames exported in `NO_PROXY` / `no_proxy` inside `sisyphus-sync@.service`
        containers so local/internal endpoints and pinned CDN hosts bypass
        `HTTP_PROXY` / `HTTPS_PROXY` even for proxied sync jobs.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    services.mihomo.extraHosts = lib.mkIf config.services.mihomo.enable (lib.mkDefault cfg.extraHosts);

    services.nodeExporter = {
      listenAddresses = lib.mkDefault [
        "127.0.0.1:${toString config.services.nodeExporter.port}"
        "${cfg.networks.hostMonitorGateway}:${toString config.services.nodeExporter.port}"
      ];
    };

    services.nixStoreMetrics.hostLabel = lib.mkDefault cfg.hostLabel;

    environment.etc = lib.optionalAttrs cfg.journald.enable {
      "systemd/journald.conf.d/10-mirror-limits.conf" = {
        replaceExisting = true;
        text =
          lib.concatStringsSep "\n" (
            [ "[Journal]" ]
            ++ lib.optional (cfg.journald.storage != null) "Storage=${cfg.journald.storage}"
            ++ [ "ForwardToSyslog=${if cfg.journald.forwardToSyslog then "yes" else "no"}" ]
            ++ lib.optional (cfg.journald.systemMaxUse != null) "SystemMaxUse=${cfg.journald.systemMaxUse}"
            ++ lib.optional (cfg.journald.runtimeMaxUse != null) "RuntimeMaxUse=${cfg.journald.runtimeMaxUse}"
          )
          + "\n";
      };
    };

    assertions =
      let
        isCleanAbsPath = p: lib.hasPrefix "/" p && !lib.hasSuffix "/" p;
        tlsFiles = [
          cfg.mirrorzTls.caFile
          cfg.mirrorzTls.certFile
          cfg.mirrorzTls.keyFile
        ];
        tlsFilesSet = lib.count (p: p != null) tlsFiles;
      in
      [
        {
          assertion = tlsFilesSet == 0 || tlsFilesSet == 3;
          message = "mirror.mirrorzTls.{caFile,certFile,keyFile} must either all be set or all be null.";
        }
        {
          assertion = isCleanAbsPath cfg.storage.hostDir;
          message = "mirror.storage.hostDir must be an absolute path without a trailing slash (got ${cfg.storage.hostDir}).";
        }
        {
          assertion = isCleanAbsPath cfg.storage.containerDir;
          message = "mirror.storage.containerDir must be an absolute path without a trailing slash (got ${cfg.storage.containerDir}).";
        }
        {
          assertion = isCleanAbsPath cfg.storage.mountpoint;
          message = "mirror.storage.mountpoint must be an absolute path without a trailing slash (got ${cfg.storage.mountpoint}).";
        }
        {
          assertion =
            cfg.storage.hostDir == cfg.storage.mountpoint
            || lib.hasPrefix "${cfg.storage.mountpoint}/" cfg.storage.hostDir;
          message = "mirror.storage.hostDir (${cfg.storage.hostDir}) must equal or sit inside mirror.storage.mountpoint (${cfg.storage.mountpoint}).";
        }
      ];

    systemd.tmpfiles.rules = [
      "d ${cfg.dataDir} 0755 root root -"
    ];
  };
}
