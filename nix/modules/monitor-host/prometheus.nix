# Prometheus, Alertmanager, and Blackbox Exporter containers.
# (Host metrics are served by the common native `node_exporter.service` on
# `monitoring.networks.pgGateway`, reached via `AddHost`.)
{
  config,
  lib,
  pkgs,
  nixLib,
  ...
}:
let
  cfg = config.monitoring;
  nets = config.virtualisation.quadlet.networks;
  vols = config.virtualisation.quadlet.volumes;
  mihomoCfg = config.services.mihomo;
  quadletLib = nixLib.quadlet { inherit lib pkgs; };
in
{
  options.monitoring.prometheus = {
    enable = lib.mkEnableOption "Prometheus, Alertmanager, and Blackbox Exporter stack" // {
      default = true;
    };
    rulesDir = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Path to the Prometheus alert rules directory (required when monitoring.prometheus.enable is true).";
    };
    configFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Host path to rendered prometheus.yml mounted read-only into Prometheus (required when monitoring.prometheus.enable is true).";
    };
    monitorPasswordFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Optional host path to the scrape basic-auth password file mounted at /run/secrets/monitor_password.";
    };
    alertmanagerConfigFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Host path to rendered alertmanager.yml mounted read-only into Alertmanager (required when monitoring.prometheus.enable is true).";
    };
    telegramBotTokenFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Optional host path to the Alertmanager Telegram bot token file mounted at /run/secrets/telegram_bot_token.";
    };
    blackboxConfigFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Host path to rendered blackbox.yml mounted read-only into Blackbox Exporter (required when monitoring.prometheus.enable is true).";
    };
    nodeExporterJobName = lib.mkOption {
      type = lib.types.str;
      default = "node_exporter_monitoring";
      description = "Prometheus scrape job name for the local monitoring host node_exporter.";
    };
    nodeExporterRole = lib.mkOption {
      type = lib.types.str;
      default = "monitoring";
      description = "Role label applied to the local monitoring host node_exporter scrape target.";
    };
    publicProbePaths = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "/" ];
      description = "Public HTTP paths probed by Blackbox Exporter against each monitored mirror host.";
    };
    mirrorHosts = lib.mkOption {
      type = lib.types.listOf (
        lib.types.submodule {
          options = {
            domain = lib.mkOption { type = lib.types.str; };
            host = lib.mkOption { type = lib.types.str; };
            site = lib.mkOption { type = lib.types.str; };
            hasMirrorIntel = lib.mkOption { type = lib.types.bool; };
            hasRsyncGateway = lib.mkOption { type = lib.types.bool; };
            hasVector = lib.mkOption {
              type = lib.types.bool;
              default = true;
            };
          };
        }
      );
      default = [ ];
      description = "Mirror host fleet descriptors scraped by Prometheus and probed by Blackbox.";
    };
    ipv6ProbeSites = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = ''
        Mirror site names to probe via IPv6-only (`http_2xx_3xx_ip6`, no IPv4 fallback).
        Requires `monitoring.ipv6ProbeNetwork.enable = true` and host IPv6 egress.
      '';
    };
  };

  config = lib.mkIf (cfg.enable && cfg.prometheus.enable) {
    assertions = [
      {
        assertion = lib.all (
          site: lib.elem site (map (h: h.site) cfg.prometheus.mirrorHosts)
        ) cfg.prometheus.ipv6ProbeSites;
        message = "monitoring.prometheus.ipv6ProbeSites must only list sites from monitoring.prometheus.mirrorHosts.";
      }
      {
        assertion = cfg.prometheus.rulesDir != null;
        message = "monitoring.prometheus.rulesDir must be set when monitoring.prometheus.enable is true.";
      }
      {
        assertion = cfg.prometheus.configFile != null;
        message = "monitoring.prometheus.configFile must be set when monitoring.prometheus.enable is true.";
      }
      {
        assertion = cfg.prometheus.alertmanagerConfigFile != null;
        message = "monitoring.prometheus.alertmanagerConfigFile must be set when monitoring.prometheus.enable is true.";
      }
      {
        assertion = cfg.prometheus.blackboxConfigFile != null;
        message = "monitoring.prometheus.blackboxConfigFile must be set when monitoring.prometheus.enable is true.";
      }
    ];

    virtualisation.quadlet.containers = {
      prometheus = quadletLib.withPullProxy mihomoCfg {
        unitConfig = {
          After = config.runtimeFiles.readyUnits ++ [
            "alertmanager.service"
            "node_exporter.service"
            "blackbox-exporter.service"
          ];
          Wants = config.runtimeFiles.readyUnits ++ [
            "alertmanager.service"
            "node_exporter.service"
            "blackbox-exporter.service"
          ];
        };
        containerConfig = {
          ContainerName = "${cfg.containerPrefix}-prometheus";
          Image = "docker.io/prom/prometheus:v3.1.0";
          Exec = lib.concatStringsSep " " [
            "--config.file=/etc/prometheus/prometheus.yml"
            "--storage.tsdb.path=/prometheus"
            "--web.enable-lifecycle"
          ];
          Network = [ nets.pg.ref ];
          NetworkAlias = [ "prometheus" ];
          AddHost = [ "node-exporter:${cfg.networks.pgGateway}" ];
          Volume = [
            "${cfg.prometheus.configFile}:/etc/prometheus/prometheus.yml:ro"
            "${cfg.prometheus.rulesDir}:/etc/prometheus/rules:ro"
            "${vols.prometheus.ref}:/prometheus"
          ]
          ++ lib.optional (
            cfg.prometheus.monitorPasswordFile != null
          ) "${cfg.prometheus.monitorPasswordFile}:/run/secrets/monitor_password:ro";
          Ulimit = [ "nofile=20000:40000" ];
          LogDriver = "journald";
        };
        serviceConfig = {
          Restart = "always";
          MemoryMax = "3G";
          CPUQuota = "200%";
        };
      };

      alertmanager = quadletLib.withPullProxy mihomoCfg {
        unitConfig = lib.optionalAttrs (config.runtimeFiles.readyUnits != [ ]) {
          After = config.runtimeFiles.readyUnits;
          Wants = config.runtimeFiles.readyUnits;
        };
        containerConfig = {
          ContainerName = "${cfg.containerPrefix}-alertmanager";
          Image = "quay.io/prometheus/alertmanager:v0.28.0";
          Exec = lib.concatStringsSep " " [
            "--config.file=/etc/alertmanager/alertmanager.yml"
            "--storage.path=/alertmanager"
          ];
          Network = [
            nets.pg.ref
          ]
          ++ lib.optional mihomoCfg.enable nets.proxy.ref;
          NetworkAlias = [ "alertmanager" ];
          AddHost = cfg.egressAddHost;
          Volume = [
            "${cfg.prometheus.alertmanagerConfigFile}:/etc/alertmanager/alertmanager.yml:ro"
            "${vols.alertmanager.ref}:/alertmanager"
          ]
          ++ lib.optional (
            cfg.prometheus.telegramBotTokenFile != null
          ) "${cfg.prometheus.telegramBotTokenFile}:/run/secrets/telegram_bot_token:ro";
          Environment = cfg.proxyEnv;
          LogDriver = "journald";
        };
        serviceConfig = {
          Restart = "always";
          MemoryMax = "512M";
          CPUQuota = "50%";
        };
      };

      blackbox-exporter = quadletLib.withPullProxy mihomoCfg {
        unitConfig = lib.optionalAttrs (config.runtimeFiles.readyUnits != [ ]) {
          After = config.runtimeFiles.readyUnits;
          Wants = config.runtimeFiles.readyUnits;
        };
        containerConfig = {
          ContainerName = "${cfg.containerPrefix}-blackbox-exporter";
          Image = "quay.io/prometheus/blackbox-exporter:v0.25.0";
          Exec = "--config.file=/etc/blackbox_exporter/blackbox.yml";
          Network = [
            nets.pg.ref
          ]
          ++ lib.optional cfg.ipv6ProbeNetwork.enable nets.probe-ipv6.ref;
          NetworkAlias = [ "blackbox-exporter" ];
          Volume = [
            "${cfg.prometheus.blackboxConfigFile}:/etc/blackbox_exporter/blackbox.yml:ro"
          ]
          ++ lib.optional (
            cfg.prometheus.monitorPasswordFile != null
          ) "${cfg.prometheus.monitorPasswordFile}:/run/secrets/monitor_password:ro";
          LogDriver = "journald";
        };
        serviceConfig = {
          Restart = "always";
          MemoryMax = "256M";
          CPUQuota = "50%";
        };
      };
    };
  };
}
