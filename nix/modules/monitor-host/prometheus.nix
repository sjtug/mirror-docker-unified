# Prometheus, Alertmanager, and Blackbox Exporter containers on g-storage.
# (Host metrics are served by the common native `node_exporter.service` on
# `10.89.20.1:9100`, reached via `AddHost = [ "node-exporter:10.89.20.1" ]`.)
{ config, lib, ... }:
let
  cfg = config.monitor.gStorage;
  nets = config.virtualisation.quadlet.networks;
  vols = config.virtualisation.quadlet.volumes;
in
{
  options.monitor.gStorage.prometheus = {
    rulesDir = lib.mkOption {
      type = lib.types.path;
      description = "Path to the Prometheus alert rules directory.";
    };
    ipv6ProbeSites = lib.mkOption {
      type = lib.types.listOf (
        lib.types.enum [
          "siyuan"
          "zhiyuan"
        ]
      );
      default = [ ];
      description = ''
        Mirror sites to probe via IPv6-only (`http_2xx_3xx_ip6`, no IPv4 fallback).
        Requires `monitor.gStorage.ipv6ProbeNetwork.enable = true` and host IPv6 egress.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    virtualisation.quadlet.containers = {
      prometheus = {
        unitConfig = {
          After = [
            "sops-install-secrets.service"
            "alertmanager.service"
            "node_exporter.service"
            "blackbox-exporter.service"
          ];
          Wants = [
            "sops-install-secrets.service"
            "alertmanager.service"
            "node_exporter.service"
            "blackbox-exporter.service"
          ];
        };
        containerConfig = {
          ContainerName = "g-storage-prometheus";
          Image = "docker.io/prom/prometheus:v3.1.0";
          Exec = lib.concatStringsSep " " [
            "--config.file=/etc/prometheus/prometheus.yml"
            "--storage.tsdb.path=/prometheus"
            "--web.enable-lifecycle"
          ];
          Network = [ nets.pg.ref ];
          NetworkAlias = [ "prometheus" ];
          AddHost = [ "node-exporter:10.89.20.1" ];
          Volume = [
            "${config.sops.templates."g-storage-prometheus.yml".path}:/etc/prometheus/prometheus.yml:ro"
            "${config.sops.secrets."g-storage/monitor-password".path}:/run/secrets/monitor_password:ro"
            "${cfg.prometheus.rulesDir}:/etc/prometheus/rules:ro"
            "${vols.prometheus.ref}:/prometheus"
          ];
          Ulimit = [ "nofile=20000:40000" ];
          LogDriver = "journald";
        };
        serviceConfig = {
          Restart = "always";
          MemoryMax = "3G";
          CPUQuota = "200%";
        };
      };

      alertmanager = {
        unitConfig = {
          After = [
            "sops-install-secrets.service"
          ]
          ++ lib.optional config.services.mihomo.enable "mihomo.service";
          Wants = [
            "sops-install-secrets.service"
          ]
          ++ lib.optional config.services.mihomo.enable "mihomo.service";
        };
        containerConfig = {
          ContainerName = "g-storage-alertmanager";
          Image = "quay.io/prometheus/alertmanager:v0.28.0";
          Exec = lib.concatStringsSep " " [
            "--config.file=/etc/alertmanager/alertmanager.yml"
            "--storage.path=/alertmanager"
          ];
          Network = [
            nets.pg.ref
            nets.proxy.ref
          ]
          ++ cfg.egressExtraNetworks;
          NetworkAlias = [ "alertmanager" ];
          AddHost = cfg.egressAddHost;
          Volume = [
            "${config.sops.templates."g-storage-alertmanager.yml".path}:/etc/alertmanager/alertmanager.yml:ro"
            "${config.sops.secrets."g-storage/telegram-bot-token".path}:/run/secrets/telegram_bot_token:ro"
            "${vols.alertmanager.ref}:/alertmanager"
          ];
          Environment = cfg.proxyEnv;
          LogDriver = "journald";
        };
        serviceConfig = {
          Restart = "always";
          MemoryMax = "512M";
          CPUQuota = "50%";
        };
      };

      blackbox-exporter = {
        unitConfig = {
          After = [ "sops-install-secrets.service" ];
          Wants = [ "sops-install-secrets.service" ];
        };
        containerConfig = {
          ContainerName = "g-storage-blackbox-exporter";
          Image = "quay.io/prometheus/blackbox-exporter:v0.25.0";
          Exec = "--config.file=/etc/blackbox_exporter/blackbox.yml";
          Network = [
            nets.pg.ref
          ]
          ++ lib.optional cfg.ipv6ProbeNetwork.enable nets.probe-ipv6.ref;
          NetworkAlias = [ "blackbox-exporter" ];
          Volume = [
            "${config.sops.templates."g-storage-blackbox.yml".path}:/etc/blackbox_exporter/blackbox.yml:ro"
            "${config.sops.secrets."g-storage/monitor-password".path}:/run/secrets/monitor_password:ro"
          ];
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
