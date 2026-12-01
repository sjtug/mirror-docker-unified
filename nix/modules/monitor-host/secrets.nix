# Declarative sops-nix secrets and rendered templates for g-storage.
{
  config,
  lib,
  nixLib,
  ...
}:
let
  cfg = config.monitor.gStorage;
  sCfg = cfg.secrets;

  renderedConfigs = nixLib.gStorageConfigs { inherit lib; } {
    monitorUsername = config.sops.placeholder."g-storage/monitor-username";
    telegramApiUrl = config.sops.placeholder."g-storage/telegram-api-url";
    telegramChatId = config.sops.placeholder."g-storage/telegram-chat-id";
    telegramProxyUrl = config.sops.placeholder."g-storage/telegram-proxy-url";
    inherit (sCfg) telegramMessageThreadId;
    inherit (cfg.prometheus) ipv6ProbeSites;
  };
in
{
  options.monitor.gStorage.secrets = {
    gStorageSopsYaml = lib.mkOption {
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
      description = "Path to SOPS-encrypted PEM mTLS server certificate for g-storage Vector.";
    };
    logServerKey = lib.mkOption {
      type = lib.types.path;
      description = "Path to SOPS-encrypted PEM mTLS server private key for g-storage Vector.";
    };
    telegramMessageThreadId = lib.mkOption {
      type = lib.types.nullOr lib.types.int;
      default = null;
      description = "Optional Telegram forum topic thread ID for Alertmanager.";
    };
  };

  config = lib.mkIf cfg.enable {
    sops.secrets = {
      "g-storage/github-client-id" = {
        sopsFile = sCfg.gStorageSopsYaml;
        format = "yaml";
        key = "GITHUB_CLIENT_ID";
      };
      "g-storage/github-client-secret" = {
        sopsFile = sCfg.gStorageSopsYaml;
        format = "yaml";
        key = "GITHUB_CLIENT_SECRET";
        # Grafana image runs as UID 472.
        uid = 472;
        mode = "0400";
        restartUnits = [ "grafana.service" ];
      };
      "g-storage/monitor-username" = {
        sopsFile = sCfg.gStorageSopsYaml;
        format = "yaml";
        key = "MONITOR_USERNAME";
      };
      "g-storage/monitor-password" = {
        sopsFile = sCfg.gStorageSopsYaml;
        format = "yaml";
        key = "MONITOR_PASSWORD";
        # Prometheus and Blackbox Exporter run as UID 65534 (nobody).
        uid = 65534;
        mode = "0400";
        restartUnits = [
          "prometheus.service"
          "blackbox-exporter.service"
        ];
      };
      "g-storage/telegram-api-url" = {
        sopsFile = sCfg.gStorageSopsYaml;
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
        restartUnits = [ "alertmanager.service" ];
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
      "g-storage/log-ca.crt" = {
        sopsFile = sCfg.logCaCert;
        format = "binary";
        mode = "0400";
        restartUnits = [ "vector.service" ];
      };
      "g-storage/log-server.crt" = {
        sopsFile = sCfg.logServerCert;
        format = "binary";
        mode = "0400";
        restartUnits = [ "vector.service" ];
      };
      "g-storage/log-server.key" = {
        sopsFile = sCfg.logServerKey;
        format = "binary";
        mode = "0400";
        restartUnits = [ "vector.service" ];
      };
    };

    sops.templates = {
      "g-storage-prometheus.yml" = {
        content = renderedConfigs.prometheusYml;
        uid = 65534;
        mode = "0400";
        restartUnits = [ "prometheus.service" ];
      };
      "g-storage-alertmanager.yml" = {
        content = renderedConfigs.alertmanagerYml;
        uid = 65534;
        mode = "0400";
        restartUnits = [ "alertmanager.service" ];
      };
      "g-storage-blackbox.yml" = {
        content = renderedConfigs.blackboxYml;
        uid = 65534;
        mode = "0400";
        restartUnits = [ "blackbox-exporter.service" ];
      };
      "g-storage-grafana.env" = {
        content = ''
          GITHUB_CLIENT_ID=${config.sops.placeholder."g-storage/github-client-id"}
        '';
        mode = "0400";
        restartUnits = [ "grafana.service" ];
      };
    };
  };
}
