# Grafana and grafana-image-renderer sidecar containers.
{
  config,
  lib,
  pkgs,
  nixLib,
  ...
}:
let
  cfg = config.monitoring;
  gCfg = cfg.grafana;
  quadletCfg = config.virtualisation.quadlet;
  nets = quadletCfg.networks;
  vols = quadletCfg.volumes;
  mihomoCfg = config.services.mihomo;
  quadletLib = nixLib.quadlet { inherit lib pkgs; };
in
{
  options.monitoring.grafana = {
    enable = lib.mkEnableOption "Grafana and grafana-image-renderer containers" // {
      default = true;
    };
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
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Path to grafana.ini (required when monitoring.grafana.enable is true).";
    };
    provisioningDir = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Path to Grafana provisioning directory (required when monitoring.grafana.enable is true).";
    };
    dashboardsDir = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Path to Grafana JSON dashboards directory (required when monitoring.grafana.enable is true).";
    };
    environmentFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Optional host path to Grafana environment file (e.g. OAuth client ID).";
    };
    githubClientSecretFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Optional host path to the GitHub OAuth client secret file mounted at /run/secrets/github_client_secret.";
    };
  };

  config = lib.mkIf (cfg.enable && gCfg.enable) {
    assertions = [
      {
        assertion = gCfg.iniFile != null;
        message = "monitoring.grafana.iniFile must be set when monitoring.grafana.enable is true.";
      }
      {
        assertion = gCfg.provisioningDir != null;
        message = "monitoring.grafana.provisioningDir must be set when monitoring.grafana.enable is true.";
      }
      {
        assertion = gCfg.dashboardsDir != null;
        message = "monitoring.grafana.dashboardsDir must be set when monitoring.grafana.enable is true.";
      }
    ];

    virtualisation.quadlet = {
      containers.grafana-image-renderer = quadletLib.withPullProxy mihomoCfg {
        containerConfig = {
          ContainerName = "${cfg.containerPrefix}-grafana-image-renderer";
          Image = "docker.io/grafana/grafana-image-renderer:${gCfg.imageRendererVersion}";
          Network = [ nets.pg.ref ];
          NetworkAlias = [ "grafana-image-renderer" ];
          Environment = {
            XDG_CONFIG_HOME = "/tmp/.chromium";
            XDG_CACHE_HOME = "/tmp/.chromium";
          };
          LogDriver = "journald";
        };
        serviceConfig = {
          Restart = "always";
          MemoryMax = "1G";
          CPUQuota = "100%";
        };
      };

      containers.grafana = quadletLib.withPullProxy mihomoCfg {
        unitConfig =
          let
            deps =
              config.runtimeFiles.readyUnits
              ++ lib.optional cfg.prometheus.enable "prometheus.service"
              ++ lib.optional cfg.logs.enable "clickhouse.service"
              ++ [ "grafana-image-renderer.service" ];
          in
          {
            After = deps;
            Wants = deps;
          };
        containerConfig = {
          ContainerName = "${cfg.containerPrefix}-grafana";
          Image = "docker.io/grafana/grafana:${gCfg.version}";
          Network = [
            nets.pg.ref
          ]
          ++ lib.optional mihomoCfg.enable nets.proxy.ref;
          NetworkAlias = [ "grafana" ];
          AddHost = cfg.egressAddHost;
          PublishPort = [ "127.0.0.1:3000:3000" ];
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
          ]
          ++ lib.optional (
            gCfg.githubClientSecretFile != null
          ) "${gCfg.githubClientSecretFile}:/run/secrets/github_client_secret:ro";
          LogDriver = "journald";
        }
        // lib.optionalAttrs (gCfg.environmentFile != null) {
          EnvironmentFile = [ gCfg.environmentFile ];
        };
        serviceConfig = {
          Restart = "always";
          MemoryMax = "2G";
          CPUQuota = "100%";
        };
      };
    };
  };
}
