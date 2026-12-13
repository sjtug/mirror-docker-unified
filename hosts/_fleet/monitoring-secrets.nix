# SJTUG monitoring-host SOPS secret adapter (for g-storage).
{
  config,
  lib,
  nixLib,
  ...
}:
let
  cfg = config.monitoring;
  sCfg = cfg.secrets;
  quadletContainers = config.virtualisation.quadlet.containers;

  logTlsFile = sopsFile: {
    inherit sopsFile;
    format = "binary";
    mode = "0400";
    restartUnits = [
      quadletContainers.vector.serviceName
    ]
    ++ lib.optional cfg.logs.clickhouse.mtlsProxy.enable "clickhouse-mtls-proxy.service";
  };

  renderedConfigs = nixLib.monitoringConfigs { inherit lib; } {
    monitorUsername = config.sops.placeholder."g-storage/monitor-username";
    monitorHostLabel = cfg.hostLabel;
    nodeExporterPort = config.services.nodeExporter.port;
    enableClickhouse = cfg.logs.enable;
    inherit (cfg.prometheus)
      nodeExporterJobName
      nodeExporterRole
      publicProbePaths
      mirrorHosts
      ipv6ProbeSites
      ;
    telegramApiUrl = config.sops.placeholder."g-storage/telegram-api-url";
    telegramChatId = config.sops.placeholder."g-storage/telegram-chat-id";
    telegramProxyUrl = config.sops.placeholder."g-storage/telegram-proxy-url";
    inherit (sCfg) telegramMessageThreadId;
  };
in
{
  imports = [ ./sops.nix ];

  options.monitoring.secrets = {
    monitoringYaml = lib.mkOption {
      type = lib.types.path;
      description = "Path to SOPS-encrypted g-storage.sops.yaml.";
    };
    botSopsYaml = lib.mkOption {
      type = lib.types.path;
      description = "Path to SOPS-encrypted bot.sops.yaml.";
    };
    logCaCert = lib.mkOption {
      type = lib.types.path;
      default = nixLib.relativeToRoot "secrets/shared/log-ca.sops.crt";
      defaultText = lib.literalExpression ''nixLib.relativeToRoot "secrets/shared/log-ca.sops.crt"'';
      description = "Path to SOPS-encrypted PEM CA certificate verifying mirror log-shipper client certs.";
    };
    logServerCert = lib.mkOption {
      type = lib.types.path;
      description = "Path to SOPS-encrypted PEM mTLS server certificate for g-storage Vector and ClickHouse proxy.";
    };
    logServerKey = lib.mkOption {
      type = lib.types.path;
      description = "Path to SOPS-encrypted PEM mTLS server private key for g-storage Vector and ClickHouse proxy.";
    };
    vectorToml = lib.mkOption {
      type = lib.types.path;
      description = "Path to SOPS-encrypted binary file containing g-storage Vector's `vector.toml` configuration.";
    };
    runtimeSopsYaml = lib.mkOption {
      type = lib.types.path;
      description = "Path to SOPS-encrypted YAML containing confidential runtime coordinates (ClickHouse mTLS proxy bind/SANs and iSCSI target IQN/backing store).";
    };
    telegramMessageThreadId = lib.mkOption {
      type = lib.types.nullOr lib.types.int;
      default = null;
      description = "Optional Telegram forum topic thread ID for Alertmanager.";
    };
  };

  config = lib.mkIf cfg.enable {
    sops.secrets =
      lib.optionalAttrs cfg.grafana.enable {
        "g-storage/github-client-id" = {
          sopsFile = sCfg.monitoringYaml;
          format = "yaml";
          key = "GITHUB_CLIENT_ID";
        };
        "g-storage/github-client-secret" = {
          sopsFile = sCfg.monitoringYaml;
          format = "yaml";
          key = "GITHUB_CLIENT_SECRET";
          # Grafana image runs as UID 472.
          uid = 472;
          mode = "0400";
          restartUnits = [ quadletContainers.grafana.serviceName ];
        };
      }
      // lib.optionalAttrs cfg.prometheus.enable {
        "g-storage/monitor-username" = {
          sopsFile = sCfg.monitoringYaml;
          format = "yaml";
          key = "MONITOR_USERNAME";
        };
        "g-storage/monitor-password" = {
          sopsFile = sCfg.monitoringYaml;
          format = "yaml";
          key = "MONITOR_PASSWORD";
          # Prometheus and Blackbox Exporter run as UID 65534 (nobody).
          uid = 65534;
          mode = "0400";
          restartUnits = [
            quadletContainers.prometheus.serviceName
            quadletContainers.blackbox-exporter.serviceName
          ];
        };
        "g-storage/telegram-api-url" = {
          sopsFile = sCfg.monitoringYaml;
          format = "yaml";
          key = "TELEGRAM_API_URL";
        };
        "g-storage/telegram-bot-token" = {
          sopsFile = sCfg.botSopsYaml;
          format = "yaml";
          key = "TELEGRAM_BOT_TOKEN";
          # Alertmanager runs as UID 65534 (nobody).
          uid = 65534;
          mode = "0400";
          restartUnits = [ quadletContainers.alertmanager.serviceName ];
        };
        "g-storage/telegram-chat-id" = {
          sopsFile = sCfg.botSopsYaml;
          format = "yaml";
          key = "TELEGRAM_CHAT_ID";
        };
        "g-storage/telegram-proxy-url" = {
          sopsFile = sCfg.botSopsYaml;
          format = "yaml";
          key = "TELEGRAM_PROXY_URL";
        };
      }
      // lib.optionalAttrs cfg.logs.enable (
        {
          "g-storage/log-ca.crt" = logTlsFile sCfg.logCaCert;
          "g-storage/log-server.crt" = logTlsFile sCfg.logServerCert;
          "g-storage/log-server.key" = logTlsFile sCfg.logServerKey;
          "g-storage/vector.toml" = {
            sopsFile = sCfg.vectorToml;
            format = "binary";
            mode = "0400";
            restartUnits = [ quadletContainers.vector.serviceName ];
          };
        }
        // lib.optionalAttrs cfg.logs.clickhouse.mtlsProxy.enable {
          "g-storage/clickhouse-proxy-bind-address" = {
            sopsFile = sCfg.runtimeSopsYaml;
            format = "yaml";
            key = "CLICKHOUSE_PROXY_BIND_ADDRESS";
          };
          "g-storage/clickhouse-proxy-server-name" = {
            sopsFile = sCfg.runtimeSopsYaml;
            format = "yaml";
            key = "CLICKHOUSE_PROXY_SERVER_NAME";
          };
          "g-storage/clickhouse-proxy-allowed-sans" = {
            sopsFile = sCfg.runtimeSopsYaml;
            format = "yaml";
            key = "CLICKHOUSE_PROXY_ALLOWED_SANS";
          };
        }
      );

    sops.templates =
      lib.optionalAttrs cfg.prometheus.enable {
        "g-storage-prometheus.yml" = {
          content = renderedConfigs.prometheusYml;
          uid = 65534;
          mode = "0400";
          restartUnits = [ quadletContainers.prometheus.serviceName ];
        };
        "g-storage-alertmanager.yml" = {
          content = renderedConfigs.alertmanagerYml;
          uid = 65534;
          mode = "0400";
          restartUnits = [ quadletContainers.alertmanager.serviceName ];
        };
        "g-storage-blackbox.yml" = {
          content = renderedConfigs.blackboxYml;
          uid = 65534;
          mode = "0400";
          restartUnits = [ quadletContainers.blackbox-exporter.serviceName ];
        };
      }
      // lib.optionalAttrs cfg.grafana.enable {
        "g-storage-grafana.env" = {
          content = ''
            GITHUB_CLIENT_ID=${config.sops.placeholder."g-storage/github-client-id"}
          '';
          mode = "0400";
          restartUnits = [ quadletContainers.grafana.serviceName ];
        };
      }
      // lib.optionalAttrs (cfg.logs.enable && cfg.logs.clickhouse.mtlsProxy.enable) {
        "clickhouse-mtls-proxy.Caddyfile" = {
          content = cfg.logs.clickhouse.mtlsProxy.renderCaddyfile {
            bindAddress = config.sops.placeholder."g-storage/clickhouse-proxy-bind-address";
            serverName = config.sops.placeholder."g-storage/clickhouse-proxy-server-name";
            allowedClientDnsSans = [
              config.sops.placeholder."g-storage/clickhouse-proxy-allowed-sans"
            ];
            caCert = config.sops.secrets."g-storage/log-ca.crt".path;
            serverCert = config.sops.secrets."g-storage/log-server.crt".path;
            serverKey = config.sops.secrets."g-storage/log-server.key".path;
          };
          mode = "0400";
          restartUnits = [ "clickhouse-mtls-proxy.service" ];
        };
      };

    # Wire protected runtime file paths into the SOPS-free monitor-host modules.
    monitoring = {
      prometheus = lib.mkIf cfg.prometheus.enable {
        configFile = lib.mkDefault config.sops.templates."g-storage-prometheus.yml".path;
        monitorPasswordFile = lib.mkDefault config.sops.secrets."g-storage/monitor-password".path;
        alertmanagerConfigFile = lib.mkDefault config.sops.templates."g-storage-alertmanager.yml".path;
        telegramBotTokenFile = lib.mkDefault config.sops.secrets."g-storage/telegram-bot-token".path;
        blackboxConfigFile = lib.mkDefault config.sops.templates."g-storage-blackbox.yml".path;
      };

      grafana = lib.mkIf cfg.grafana.enable {
        environmentFile = lib.mkDefault config.sops.templates."g-storage-grafana.env".path;
        githubClientSecretFile = lib.mkDefault config.sops.secrets."g-storage/github-client-secret".path;
      };

      logs = lib.mkIf cfg.logs.enable {
        vectorTomlFile = lib.mkDefault config.sops.secrets."g-storage/vector.toml".path;
        tls = {
          caFile = lib.mkDefault config.sops.secrets."g-storage/log-ca.crt".path;
          certFile = lib.mkDefault config.sops.secrets."g-storage/log-server.crt".path;
          keyFile = lib.mkDefault config.sops.secrets."g-storage/log-server.key".path;
        };
        clickhouse.mtlsProxy.configFile = lib.mkIf cfg.logs.clickhouse.mtlsProxy.enable (
          lib.mkDefault config.sops.templates."clickhouse-mtls-proxy.Caddyfile".path
        );
      };
    };
  };
}
