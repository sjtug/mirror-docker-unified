# Grafana and grafana-image-renderer sidecar containers on g-storage.
{
  config,
  lib,
  pkgs,
  nixLib,
  ...
}:
let
  cfg = config.monitor.gStorage;
  gCfg = cfg.grafana;
  quadletCfg = config.virtualisation.quadlet;
  nets = quadletCfg.networks;
  vols = quadletCfg.volumes;
  mihomoCfg = config.services.mihomo;
  quadletLib = nixLib.quadlet { inherit lib pkgs; };
in
{
  options.monitor.gStorage.grafana = {
    version = lib.mkOption {
      type = lib.types.str;
      default = "11.6.3";
      description = "Official docker.io/grafana/grafana image tag (>= 11.6.0 required by grafana-clickhouse-datasource 4.x).";
    };
    imageRendererVersion = lib.mkOption {
      type = lib.types.str;
      default = "3.12.9";
      description = "Official docker.io/grafana/grafana-image-renderer sidecar image tag.";
    };
    clickhousePlugin = lib.mkOption {
      type = lib.types.package;
      default = pkgs.grafanaPlugins.grafana-clickhouse-datasource;
      defaultText = lib.literalExpression "pkgs.grafanaPlugins.grafana-clickhouse-datasource";
      description = "Signed, statically linked grafana-clickhouse-datasource plugin directory mounted read-only into Grafana.";
    };
    iniFile = lib.mkOption {
      type = lib.types.path;
      description = "Path to grafana.ini.";
    };
    provisioningDir = lib.mkOption {
      type = lib.types.path;
      description = "Path to Grafana provisioning directory.";
    };
    dashboardsDir = lib.mkOption {
      type = lib.types.path;
      description = "Path to Grafana JSON dashboards directory.";
    };
  };

  config = lib.mkIf cfg.enable {
    virtualisation.quadlet = {
      containers.grafana-image-renderer = {
        containerConfig = {
          ContainerName = "g-storage-grafana-image-renderer";
          Image = "docker.io/grafana/grafana-image-renderer:${gCfg.imageRendererVersion}";
          Network = [ nets.pg.ref ];
          NetworkAlias = [ "grafana-image-renderer" ];
          Environment = {
            XDG_CONFIG_HOME = "/tmp/.chromium";
            XDG_CACHE_HOME = "/tmp/.chromium";
          };
          LogDriver = "journald";
        }
        // quadletLib.mkPullProxyArgs mihomoCfg;
        serviceConfig = {
          Restart = "always";
          MemoryMax = "1G";
          CPUQuota = "100%";
        }
        // quadletLib.mkPullProxyEnv mihomoCfg;
      };

      containers.grafana = {
        unitConfig = {
          After = [
            "sops-install-secrets.service"
            "prometheus.service"
            "clickhouse.service"
            "grafana-image-renderer.service"
          ]
          ++ lib.optional config.services.mihomo.enable "mihomo.service";
          Wants = [
            "sops-install-secrets.service"
            "prometheus.service"
            "clickhouse.service"
            "grafana-image-renderer.service"
          ]
          ++ lib.optional config.services.mihomo.enable "mihomo.service";
        };
        containerConfig = {
          ContainerName = "g-storage-grafana";
          Image = "docker.io/grafana/grafana:${gCfg.version}";
          Network = [
            nets.pg.ref
            nets.proxy.ref
          ];
          NetworkAlias = [ "grafana" ];
          AddHost = cfg.egressAddHost;
          PublishPort = [ "127.0.0.1:3000:3000" ];
          EnvironmentFile = [ config.sops.templates."g-storage-grafana.env".path ];
          Environment = cfg.proxyEnv // {
            GF_RENDERING_SERVER_URL = "http://grafana-image-renderer:8081/render";
            GF_RENDERING_CALLBACK_URL = "http://grafana:3000/";
          };
          Volume = [
            "${vols.grafana.ref}:/var/lib/grafana"
            "${gCfg.iniFile}:/etc/grafana/grafana.ini:ro"
            "${gCfg.provisioningDir}:/etc/grafana/provisioning:ro"
            "${gCfg.dashboardsDir}:/var/lib/grafana/dashboards:ro"
            "${gCfg.clickhousePlugin}:/var/lib/grafana/plugins/grafana-clickhouse-datasource:ro"
            "${config.sops.secrets."g-storage/github-client-secret".path}:/run/secrets/github_client_secret:ro"
          ];
          LogDriver = "journald";
        }
        // quadletLib.mkPullProxyArgs mihomoCfg;
        serviceConfig = {
          Restart = "always";
          MemoryMax = "2G";
          CPUQuota = "100%";
        }
        // quadletLib.mkPullProxyEnv mihomoCfg;
      };
    };
  };
}
