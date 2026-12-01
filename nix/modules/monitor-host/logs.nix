# Centralized mirror log ingestion pipeline (Vector mTLS -> ClickHouse) on g-storage.
{
  config,
  lib,
  pkgs,
  nixLib,
  ...
}:
let
  cfg = config.monitor.gStorage;
  lCfg = cfg.logs;
  chCfg = lCfg.clickhouse;
  nets = config.virtualisation.quadlet.networks;
  vols = config.virtualisation.quadlet.volumes;
  mihomoCfg = config.services.mihomo;
  quadletLib = nixLib.quadlet { inherit lib pkgs; };

  # Use ExecStartPre rather than systemd-tmpfiles because /data/sjtug is owned
  # by non-root `sjtug:sjtug`, causing systemd-tmpfiles to reject creating
  # differently-owned `101:101` child directories as an unsafe path transition.
  prepareClickhouseDirs = pkgs.writeShellScript "clickhouse-prepare-dirs" ''
    set -euo pipefail
    ${pkgs.coreutils}/bin/install -d -m 0750 -o 101 -g 101 \
      ${lib.escapeShellArg chCfg.dataDir} \
      ${lib.escapeShellArg "${chCfg.dataDir}/data"} \
      ${lib.escapeShellArg "${chCfg.dataDir}/logs"}
  '';
in
{
  options.monitor.gStorage.logs = {
    vectorTomlFile = lib.mkOption {
      type = lib.types.path;
      description = "Path to g-storage Vector config (vector.toml).";
    };
    repositoriesCsvFile = lib.mkOption {
      type = lib.types.path;
      description = "Path to the known mirror repositories CSV lookup table mounted for Vector enrichment.";
    };
    publishPorts = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "5105:5105" ];
      description = ''
        Host port publications for the mTLS-authenticated Vector v2 log receiver
        (defaults to `5105:5105`; client certificates signed by `log-ca.crt` are
        strictly required).
      '';
    };

    clickhouse = {
      version = lib.mkOption {
        type = lib.types.str;
        default = "25.8-alpine";
        description = "Official docker.io/clickhouse/clickhouse-server image tag.";
      };
      dataDir = lib.mkOption {
        type = lib.types.str;
        default = "/data/sjtug/clickhouse";
        description = "Host directory (backed by /dev/sdb1 on g-storage) storing ClickHouse data/ and logs/.";
      };
      configDir = lib.mkOption {
        type = lib.types.path;
        description = "Directory of ClickHouse server XML fragments mounted to /etc/clickhouse-server/config.d.";
      };
      usersDir = lib.mkOption {
        type = lib.types.path;
        description = "Directory of ClickHouse user/profile XML fragments mounted to /etc/clickhouse-server/users.d.";
      };
      initDbDir = lib.mkOption {
        type = lib.types.path;
        description = "Directory of idempotent SQL init scripts mounted to /docker-entrypoint-initdb.d.";
      };
      publishPorts = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [
          "127.0.0.1:8123:8123"
        ];
        description = "Loopback-only host port publications for local HTTP SQL / ping checks (avoids colliding with co-resident services on :9000).";
      };
      memoryMax = lib.mkOption {
        type = lib.types.str;
        default = "8G";
        description = "systemd cgroup MemoryMax for g-storage-clickhouse.";
      };
      cpuQuota = lib.mkOption {
        type = lib.types.str;
        default = "400%";
        description = "systemd cgroup CPUQuota for g-storage-clickhouse.";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    virtualisation.quadlet.containers = {
      clickhouse = {
        unitConfig = lib.optionalAttrs mihomoCfg.enable {
          After = [ "mihomo.service" ];
          Wants = [ "mihomo.service" ];
        };
        containerConfig = {
          ContainerName = "g-storage-clickhouse";
          Image = "docker.io/clickhouse/clickhouse-server:${chCfg.version}";
          Network = [ nets.pg.ref ];
          NetworkAlias = [ "clickhouse" ];
          Environment = {
            CLICKHOUSE_ALWAYS_RUN_INITDB_SCRIPTS = "true";
          };
          Volume = [
            "${chCfg.dataDir}/data:/var/lib/clickhouse"
            "${chCfg.dataDir}/logs:/var/log/clickhouse-server"
            "${chCfg.configDir}:/etc/clickhouse-server/config.d:ro"
            "${chCfg.usersDir}:/etc/clickhouse-server/users.d:ro"
            "${chCfg.initDbDir}:/docker-entrypoint-initdb.d:ro"
          ];
          Ulimit = [ "nofile=262144:262144" ];
          LogDriver = "journald";
        }
        // quadletLib.mkPullProxyArgs mihomoCfg
        // lib.optionalAttrs (chCfg.publishPorts != [ ]) {
          PublishPort = chCfg.publishPorts;
        };
        serviceConfig = {
          Restart = "always";
          MemoryMax = chCfg.memoryMax;
          CPUQuota = chCfg.cpuQuota;
          ExecStartPre = [ "${prepareClickhouseDirs}" ];
        }
        // quadletLib.mkPullProxyEnv mihomoCfg;
      };

      vector = {
        unitConfig = {
          After = [
            "sops-install-secrets.service"
            "clickhouse.service"
          ]
          ++ lib.optional mihomoCfg.enable "mihomo.service";
          Wants = [
            "sops-install-secrets.service"
            "clickhouse.service"
          ]
          ++ lib.optional mihomoCfg.enable "mihomo.service";
        };
        containerConfig = {
          ContainerName = "g-storage-vector";
          Image = "docker.io/timberio/vector:0.55.0-alpine";
          Exec = "--config /etc/vector/vector.toml";
          Network = [ nets.pg.ref ];
          NetworkAlias = [ "vector" ];
          Volume = [
            "${lCfg.vectorTomlFile}:/etc/vector/vector.toml:ro"
            "${lCfg.repositoriesCsvFile}:/etc/vector/repositories.csv:ro"
            "${vols.vector.ref}:/var/lib/vector"
            "${config.sops.secrets."g-storage/log-ca.crt".path}:/etc/vector/tls/ca.crt:ro"
            "${config.sops.secrets."g-storage/log-server.crt".path}:/etc/vector/tls/server.crt:ro"
            "${config.sops.secrets."g-storage/log-server.key".path}:/etc/vector/tls/server.key:ro"
          ];
          Ulimit = [ "nofile=65536:131072" ];
          LogDriver = "journald";
        }
        // quadletLib.mkPullProxyArgs mihomoCfg
        // lib.optionalAttrs (lCfg.publishPorts != [ ]) {
          PublishPort = lCfg.publishPorts;
        };
        serviceConfig = {
          Restart = "always";
          MemoryMax = "1G";
          CPUQuota = "200%";
        }
        // quadletLib.mkPullProxyEnv mihomoCfg;
      };
    };
  };
}
