# Edge observability containers: Vector access-log pipeline (NJU mirrorz-log +
# repo metrics) and cAdvisor.
# (Host/container service logs, Caddy WAF logs, and Caddy access logs are
# shipped to g-storage ClickHouse by the native `mirror-log-shipper.service`.)
{
  config,
  lib,
  pkgs,
  nixLib,
  ...
}:
let
  cfg = config.mirror;
  quadletCfg = config.virtualisation.quadlet;
  quadletLib = nixLib.quadlet { inherit lib pkgs; };
  nets = quadletCfg.networks;
  mihomoCfg = config.services.mihomo;
  pullUnitDeps = lib.optionalAttrs mihomoCfg.enable {
    unitConfig = {
      After = [ "mihomo.service" ];
      Wants = [ "mihomo.service" ];
    };
  };
in
{
  options.mirror = {
    vector = {
      configFile = lib.mkOption {
        type = lib.types.path;
        default = nixLib.relativeToRoot "vector/vector.yaml";
        defaultText = lib.literalExpression ''nixLib.relativeToRoot "vector/vector.yaml"'';
        description = "Path to vector.yaml.";
      };
      centralSinkFile = lib.mkOption {
        type = lib.types.path;
        default = nixLib.relativeToRoot "vector/central-sink.yaml";
        defaultText = lib.literalExpression ''nixLib.relativeToRoot "vector/central-sink.yaml"'';
        description = "Path to central-sink.yaml.";
      };
      runScript = lib.mkOption {
        type = lib.types.path;
        default = nixLib.relativeToRoot "vector/run.sh";
        defaultText = lib.literalExpression ''nixLib.relativeToRoot "vector/run.sh"'';
        description = "Path to Vector entrypoint run.sh.";
      };
      repositoriesCsv = lib.mkOption {
        type = lib.types.path;
        default = cfg.caddy.generated.repositoriesCsv;
        defaultText = lib.literalExpression "config.mirror.caddy.generated.repositoriesCsv";
        description = "Path to the host's repositories.csv lookup table.";
      };
      tlsDir = lib.mkOption {
        type = lib.types.str;
        default = "/etc/mirrorz/vector/tls";
        description = "Host directory holding Vector mTLS client credentials (ca.crt, client.crt, client.key).";
      };
      requireCentralForwarding = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Require NJU mirrorz-log mTLS credentials to be present in tlsDir (if false, Vector still serves local repo metrics when credentials are absent).";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.tmpfiles.rules = [
      "d ${cfg.dataDir}/vector 0755 root root -"
      "d ${cfg.vector.tlsDir} 0755 root root -"
    ];

    virtualisation.quadlet.containers = {
      vector = {
        containerConfig = {
          ContainerName = "${cfg.site}-vector";
          Image = "docker.io/timberio/vector:0.55.0-alpine";
          Entrypoint = "/etc/vector/run.sh";
          User = "0:0";
          ReadOnly = true;
          NoNewPrivileges = true;
          DropCapability = [ "ALL" ];
          Network = [ nets.ipv6-service-net.ref ];
          NetworkAlias = [ "vector" ];
          Environment = {
            VECTOR_ORG = "sjtug";
            VECTOR_SERVER = cfg.site;
            VECTOR_REQUIRE_CENTRAL_FORWARDING = lib.boolToString cfg.vector.requireCentralForwarding;
          };
          Volume = [
            "${cfg.vector.configFile}:/etc/vector/vector.yaml:ro"
            "${cfg.vector.centralSinkFile}:/etc/vector/central-sink.yaml:ro"
            "${cfg.vector.runScript}:/etc/vector/run.sh:ro"
            "${cfg.vector.repositoriesCsv}:/etc/vector/repositories.csv:ro"
            "${cfg.dataDir}/vector:/var/lib/vector"
            "${cfg.dataDir}/caddy/log:/var/log/caddy:ro"
            "${cfg.vector.tlsDir}:/etc/mirrorz/vector/tls:ro"
          ];
          Tmpfs = [ "/tmp:rw,noexec,nosuid,nodev,size=64m" ];
          StopTimeout = 30;
          Ulimit = [ "nofile=262144:262144" ];
          LogDriver = "journald";
        }
        // quadletLib.mkPullProxyArgs mihomoCfg;
        serviceConfig = {
          Restart = "always";
        }
        // quadletLib.mkMemLimits { memoryMax = "2G"; }
        // quadletLib.mkPullProxyEnv mihomoCfg;
      }
      // pullUnitDeps;

      cadvisor = {
        containerConfig = {
          ContainerName = "${cfg.site}-cadvisor";
          Image = "gcr.io/cadvisor/cadvisor:v0.47.2";
          Network = [ nets.monitor-net.ref ];
          NetworkAlias = [ "cadvisor" ];
          Volume = [
            "/:/rootfs:ro"
            # Omit /var/run:/var/run:ro: in Alpine cAdvisor, /var/run -> /run, so
            # bind-mounting host /var/run read-only blocks crun from opening /run/.containerenv.
            "/sys:/sys:ro"
            "/var/lib/containers:/var/lib/containers:ro"
            "/dev/disk:/dev/disk:ro"
          ];
          Ulimit = quadletLib.defaultUlimits;
          LogDriver = "journald";
        }
        // quadletLib.mkPullProxyArgs mihomoCfg;
        serviceConfig = {
          Restart = "always";
        }
        // quadletLib.mkMemLimits { memoryMax = "2G"; }
        // quadletLib.mkPullProxyEnv mihomoCfg;
      }
      // pullUnitDeps;
    };
  };
}
