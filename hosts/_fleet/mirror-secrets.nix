# SJTUG mirror-host SOPS secret adapter.
#
# Maps encrypted SOPS files into protected `/run/secrets/*` runtime files and
# wires them into the SOPS-free `nix/modules/mirror-host/` runtime-file options,
# declaring only the secrets required by enabled capabilities.
{
  config,
  lib,
  nixLib,
  ...
}:
let
  cfg = config.mirror;
  sCfg = cfg.secrets;
  quadletContainers = config.virtualisation.quadlet.containers;

  vectorEnabled = cfg.vector.enable;
  forwardLogs = vectorEnabled && cfg.vector.centralForwarding != "disabled";
  needLogTls = cfg.logShipper.enable || cfg.s3Backfill.enable;
  needMirrorzTls = sCfg.mirrorzTls != null && (cfg.banDream.enable || forwardLogs);
  needS3Env =
    sCfg.s3Env != null
    && (sCfg.workerS3 || cfg.mirrorIntel.enable || cfg.rsyncGateway.enable || cfg.s3Backfill.enable);
  needPgEnv = sCfg.pgEnv != null && (sCfg.workerPg || cfg.postgres.enable || cfg.rsyncGateway.enable);
  needBanDreamSecret = cfg.banDream.enable && cfg.banDream.url == null;
  needClickhouseHost = cfg.s3Backfill.enable && cfg.s3Backfill.clickhouse.host == null;
  needClickhousePort = cfg.s3Backfill.enable && cfg.s3Backfill.clickhouse.port == null;

  binary = sopsFile: restartUnits: {
    inherit sopsFile restartUnits;
    format = "binary";
    mode = "0400";
  };
  dotenv = sopsFile: restartUnits: {
    inherit sopsFile restartUnits;
    format = "dotenv";
    key = "";
    mode = "0400";
  };
  logRestarts = lib.optional cfg.logShipper.enable "mirror-log-shipper.service";
  mirrorzRestarts = lib.optional forwardLogs quadletContainers.vector.serviceName;
  gatewayRestarts = lib.optional cfg.rsyncGateway.enable quadletContainers.rsync-gateway.serviceName;
in
{
  imports = [ ./sops.nix ];

  options.mirror.secrets = {
    caddyEnv = lib.mkOption {
      type = lib.types.path;
      description = "SOPS-encrypted dotenv file for Caddy (`MONITOR_USER`, `MONITOR_PASSWORD_HASHED`, etc.).";
    };
    workerS3 = lib.mkEnableOption "mounting the S3 environment in Sisyphus workers";
    workerPg = lib.mkEnableOption "mounting the PostgreSQL environment in Sisyphus workers";
    pgEnv = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Optional SOPS-encrypted dotenv file for PostgreSQL, rsync-gateway, and Sisyphus (`/secrets_pg`).";
    };
    s3Env = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Optional SOPS-encrypted dotenv file with S3 credentials for mirror-intel, rsync-gateway, S3 backfill, and Sisyphus (`/secrets_s3`).";
    };
    mirrorCloneEnv = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Optional SOPS-encrypted dotenv file for Sisyphus mirror-clone environment (`PROJECT_ID`, `GOOGLE_APPLICATION_CREDENTIALS`).";
    };
    logShipperYaml = lib.mkOption {
      type = lib.types.path;
      default = nixLib.relativeToRoot "secrets/mirrors/log-shipper.sops.yaml";
      defaultText = lib.literalExpression ''nixLib.relativeToRoot "secrets/mirrors/log-shipper.sops.yaml"'';
      description = "SOPS-encrypted YAML file providing `G_STORAGE_VECTOR_ENDPOINT` for mirror-log-shipper.";
    };
    endpointsYaml = lib.mkOption {
      type = lib.types.path;
      default = nixLib.relativeToRoot "secrets/mirrors/endpoints.sops.yaml";
      defaultText = lib.literalExpression ''nixLib.relativeToRoot "secrets/mirrors/endpoints.sops.yaml"'';
      description = "SOPS-encrypted YAML file providing sensitive mirror endpoints (`BAN_DREAM_URL`, `G_STORAGE_CLICKHOUSE_HOST`, `G_STORAGE_CLICKHOUSE_PORT`).";
    };
    monitorTlsYaml = lib.mkOption {
      type = lib.types.path;
      default = nixLib.relativeToRoot "secrets/mirrors/monitor-tls.sops.yaml";
      defaultText = lib.literalExpression ''nixLib.relativeToRoot "secrets/mirrors/monitor-tls.sops.yaml"'';
      description = "SOPS-encrypted YAML file providing the central monitoring TLS server name (`MONITOR_TLS_SERVER_NAME`).";
    };
    vectorYaml = lib.mkOption {
      type = lib.types.path;
      default = nixLib.relativeToRoot "secrets/mirrors/vector.sops.yaml";
      defaultText = lib.literalExpression ''nixLib.relativeToRoot "secrets/mirrors/vector.sops.yaml"'';
      description = "SOPS-encrypted binary file containing edge Vector's `vector.yaml` pipeline configuration.";
    };
    vectorCentralSinkYaml = lib.mkOption {
      type = lib.types.path;
      default = nixLib.relativeToRoot "secrets/mirrors/vector-central-sink.sops.yaml";
      defaultText = lib.literalExpression ''nixLib.relativeToRoot "secrets/mirrors/vector-central-sink.sops.yaml"'';
      description = "SOPS-encrypted binary file containing edge Vector's `central-sink.yaml` mirrorz-log sink configuration.";
    };
    logCaCert = lib.mkOption {
      type = lib.types.path;
      default = nixLib.relativeToRoot "secrets/shared/log-ca.sops.crt";
      defaultText = lib.literalExpression ''nixLib.relativeToRoot "secrets/shared/log-ca.sops.crt"'';
      description = "SOPS-encrypted PEM CA certificate verifying monitoring host's mTLS receiver/proxy.";
    };
    logClientCert = lib.mkOption {
      type = lib.types.path;
      description = "SOPS-encrypted per-host PEM mTLS client certificate for mirror-log-shipper and S3 backfill.";
    };
    logClientKey = lib.mkOption {
      type = lib.types.path;
      description = "SOPS-encrypted per-host PEM mTLS client private key for mirror-log-shipper and S3 backfill.";
    };
    mirrorzTls = lib.mkOption {
      type = lib.types.nullOr (
        lib.types.submodule {
          options = {
            caCert = lib.mkOption {
              type = lib.types.path;
              description = "SOPS-encrypted PEM CA certificate for mirrorz-log / BanDream mTLS.";
            };
            clientCert = lib.mkOption {
              type = lib.types.path;
              description = "SOPS-encrypted PEM client certificate for mirrorz-log / BanDream mTLS.";
            };
            clientKey = lib.mkOption {
              type = lib.types.path;
              description = "SOPS-encrypted PEM client private key for mirrorz-log / BanDream mTLS.";
            };
          };
        }
      );
      default = null;
      description = "Optional SOPS-encrypted shared mirrorz-log / BanDream mTLS credentials (replaces out-of-band `/etc/mirrorz/vector/tls` when set).";
    };
    gitCredentials = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Optional SOPS-encrypted binary file mounted at `/root/.git-credentials` in Sisyphus workers.";
    };
    archlinuxCnEnv = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Optional SOPS-encrypted binary dotenv snippet mounted at `/run/secrets/archlinux-cn.sh` in Sisyphus workers.";
    };
    gcpCredentials = lib.mkOption {
      type = lib.types.nullOr (
        lib.types.submodule {
          options = {
            sopsFile = lib.mkOption {
              type = lib.types.path;
              description = "SOPS-encrypted JSON service account key for BigQuery/GCP.";
            };
            containerFilename = lib.mkOption {
              type = lib.types.str;
              description = "Filename under `/secrets_gcp/` inside the Sisyphus worker container.";
            };
          };
        }
      );
      default = null;
      description = "Optional GCP service account JSON mounted under `/secrets_gcp/<containerFilename>` in Sisyphus workers.";
    };
    sshKeys = lib.mkOption {
      type = lib.types.attrsOf lib.types.path;
      default = { };
      description = "Map of container filename to SOPS-encrypted binary SSH private key mounted read-only at `/secrets_ssh/<name>` in Sisyphus workers.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = !sCfg.workerS3 || sCfg.s3Env != null;
        message = "mirror.secrets.workerS3 requires mirror.secrets.s3Env.";
      }
      {
        assertion = !sCfg.workerPg || sCfg.pgEnv != null;
        message = "mirror.secrets.workerPg requires mirror.secrets.pgEnv.";
      }
    ];

    sops.secrets = {
      "mirror/caddy.env" = dotenv sCfg.caddyEnv [ quadletContainers.caddy.serviceName ];
    }
    // lib.optionalAttrs vectorEnabled {
      "mirror/vector.yaml" = binary sCfg.vectorYaml [ quadletContainers.vector.serviceName ];
    }
    // lib.optionalAttrs forwardLogs {
      "mirror/vector-central-sink.yaml" = binary sCfg.vectorCentralSinkYaml mirrorzRestarts;
    }
    // lib.optionalAttrs cfg.logShipper.enable {
      "mirror/g-storage-vector-endpoint" = {
        sopsFile = sCfg.logShipperYaml;
        format = "yaml";
        key = "G_STORAGE_VECTOR_ENDPOINT";
      };
    }
    // lib.optionalAttrs needBanDreamSecret {
      "mirror/ban-dream-url" = {
        sopsFile = sCfg.endpointsYaml;
        format = "yaml";
        key = "BAN_DREAM_URL";
      };
    }
    // lib.optionalAttrs needClickhouseHost {
      "mirror/g-storage-clickhouse-host" = {
        sopsFile = sCfg.endpointsYaml;
        format = "yaml";
        key = "G_STORAGE_CLICKHOUSE_HOST";
      };
    }
    // lib.optionalAttrs needClickhousePort {
      "mirror/g-storage-clickhouse-port" = {
        sopsFile = sCfg.endpointsYaml;
        format = "yaml";
        key = "G_STORAGE_CLICKHOUSE_PORT";
      };
    }
    // lib.optionalAttrs needLogTls {
      "mirror/monitor-tls-server-name" = {
        sopsFile = sCfg.monitorTlsYaml;
        format = "yaml";
        key = "MONITOR_TLS_SERVER_NAME";
      };
      "log-tls/ca.crt" = binary sCfg.logCaCert logRestarts;
      "log-tls/client.crt" = binary sCfg.logClientCert logRestarts;
      "log-tls/client.key" = binary sCfg.logClientKey logRestarts;
    }
    // lib.optionalAttrs needMirrorzTls {
      "mirrorz-tls/ca.crt" = binary sCfg.mirrorzTls.caCert mirrorzRestarts;
      "mirrorz-tls/client.crt" = binary sCfg.mirrorzTls.clientCert mirrorzRestarts;
      "mirrorz-tls/client.key" = binary sCfg.mirrorzTls.clientKey mirrorzRestarts;
    }
    // lib.optionalAttrs needPgEnv {
      "mirror/pg.env" = dotenv sCfg.pgEnv (
        lib.optional cfg.postgres.enable quadletContainers.postgres.serviceName ++ gatewayRestarts
      );
    }
    // lib.optionalAttrs needS3Env {
      "mirror/mirror-intel.env" = dotenv sCfg.s3Env (
        lib.optional cfg.mirrorIntel.enable quadletContainers.mirror-intel.serviceName ++ gatewayRestarts
      );
    }
    // lib.optionalAttrs (sCfg.mirrorCloneEnv != null) {
      "mirror/mirror-clone.env" = dotenv sCfg.mirrorCloneEnv [ ];
    }
    // lib.optionalAttrs (sCfg.gitCredentials != null) {
      "mirror/git-credentials" = binary sCfg.gitCredentials [ ];
    }
    // lib.optionalAttrs (sCfg.archlinuxCnEnv != null) {
      "mirror/lug-secrets.sh" = binary sCfg.archlinuxCnEnv [ ];
    }
    // lib.optionalAttrs (sCfg.gcpCredentials != null) {
      "mirror/gcp-credentials" = {
        sopsFile = sCfg.gcpCredentials.sopsFile;
        format = "json";
        key = "";
        mode = "0400";
      };
    }
    // lib.mapAttrs' (
      name: sopsFile: lib.nameValuePair "mirror/ssh/${name}" (binary sopsFile [ ])
    ) sCfg.sshKeys;

    sops.templates =
      lib.optionalAttrs needBanDreamSecret {
        "mirror-ban-dream.env" = {
          content = ''
            BAN_DREAM_URL=${config.sops.placeholder."mirror/ban-dream-url"}
          '';
          mode = "0400";
        };
      }
      // lib.optionalAttrs cfg.logShipper.enable {
        "mirror-log-shipper.yaml" = {
          content = cfg.logShipper.renderConfig {
            address = config.sops.placeholder."mirror/g-storage-vector-endpoint";
            serverName = config.sops.placeholder."mirror/monitor-tls-server-name";
            caFile = config.sops.secrets."log-tls/ca.crt".path;
            crtFile = config.sops.secrets."log-tls/client.crt".path;
            keyFile = config.sops.secrets."log-tls/client.key".path;
          };
          mode = "0400";
          restartUnits = [ "mirror-log-shipper.service" ];
        };
      }
      // lib.optionalAttrs cfg.s3Backfill.enable {
        "mirror-s3-backfill.json" = {
          content = cfg.s3Backfill.renderConfig {
            clickhouseHost =
              if cfg.s3Backfill.clickhouse.host != null then
                cfg.s3Backfill.clickhouse.host
              else
                config.sops.placeholder."mirror/g-storage-clickhouse-host";
            clickhousePort =
              if cfg.s3Backfill.clickhouse.port != null then
                cfg.s3Backfill.clickhouse.port
              else
                config.sops.placeholder."mirror/g-storage-clickhouse-port";
            serverName = config.sops.placeholder."mirror/monitor-tls-server-name";
            caCert = config.sops.secrets."log-tls/ca.crt".path;
            clientCert = config.sops.secrets."log-tls/client.crt".path;
            clientKey = config.sops.secrets."log-tls/client.key".path;
          };
          mode = "0400";
        };
      };

    # Wire protected runtime file paths into the SOPS-free mirror-host modules.
    mirror = {
      storage.s3.environmentFile = lib.mkIf needS3Env (
        lib.mkDefault config.sops.secrets."mirror/mirror-intel.env".path
      );

      mirrorzTls = lib.mkIf needMirrorzTls {
        caFile = lib.mkDefault config.sops.secrets."mirrorz-tls/ca.crt".path;
        certFile = lib.mkDefault config.sops.secrets."mirrorz-tls/client.crt".path;
        keyFile = lib.mkDefault config.sops.secrets."mirrorz-tls/client.key".path;
      };

      caddy.environmentFile = lib.mkDefault config.sops.secrets."mirror/caddy.env".path;

      postgres.environmentFile = lib.mkIf needPgEnv (
        lib.mkDefault config.sops.secrets."mirror/pg.env".path
      );

      vector = lib.mkIf vectorEnabled {
        configFile = lib.mkDefault config.sops.secrets."mirror/vector.yaml".path;
        centralSinkFile = lib.mkIf forwardLogs (
          lib.mkDefault config.sops.secrets."mirror/vector-central-sink.yaml".path
        );
      };

      banDream.environmentFile = lib.mkIf needBanDreamSecret (
        lib.mkDefault config.sops.templates."mirror-ban-dream.env".path
      );

      logShipper.configFile = lib.mkIf cfg.logShipper.enable (
        lib.mkDefault config.sops.templates."mirror-log-shipper.yaml".path
      );

      s3Backfill.configFile = lib.mkIf cfg.s3Backfill.enable (
        lib.mkDefault config.sops.templates."mirror-s3-backfill.json".path
      );

      sisyphus = {
        secretMounts =
          lib.optionalAttrs (sCfg.gitCredentials != null) {
            "/root/.git-credentials" = config.sops.secrets."mirror/git-credentials".path;
          }
          // lib.optionalAttrs (sCfg.archlinuxCnEnv != null) {
            "/run/secrets/archlinux-cn.sh" = config.sops.secrets."mirror/lug-secrets.sh".path;
          }
          // lib.optionalAttrs (sCfg.workerS3 && needS3Env) {
            "/secrets_s3" = config.sops.secrets."mirror/mirror-intel.env".path;
          }
          // lib.optionalAttrs (sCfg.workerPg && needPgEnv) {
            "/secrets_pg" = config.sops.secrets."mirror/pg.env".path;
          }
          // lib.optionalAttrs (sCfg.gcpCredentials != null) {
            "/secrets_gcp/${sCfg.gcpCredentials.containerFilename}" =
              config.sops.secrets."mirror/gcp-credentials".path;
          }
          // lib.mapAttrs' (
            name: _: lib.nameValuePair "/secrets_ssh/${name}" config.sops.secrets."mirror/ssh/${name}".path
          ) sCfg.sshKeys;

        environmentFiles = lib.optional (
          sCfg.mirrorCloneEnv != null
        ) config.sops.secrets."mirror/mirror-clone.env".path;
      };
    };
  };
}
