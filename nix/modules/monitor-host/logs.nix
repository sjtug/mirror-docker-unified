# Centralized mirror log ingestion pipeline (Vector mTLS -> ClickHouse).
{
  config,
  lib,
  pkgs,
  nixLib,
  ...
}:
let
  cfg = config.monitoring;
  lCfg = cfg.logs;
  chCfg = lCfg.clickhouse;
  mpCfg = chCfg.mtlsProxy;
  nets = config.virtualisation.quadlet.networks;
  vols = config.virtualisation.quadlet.volumes;
  mihomoCfg = config.services.mihomo;
  quadletLib = nixLib.quadlet { inherit lib pkgs; };

  # Use ExecStartPre rather than systemd-tmpfiles so ClickHouse data dirs
  # owned by uid/gid 101 work even when mounted beneath non-root parent dirs.
  prepareClickhouseDirs = pkgs.writeShellScript "clickhouse-prepare-dirs" ''
    set -euo pipefail
    ${pkgs.coreutils}/bin/install -d -m 0750 -o 101 -g 101 \
      ${lib.escapeShellArg chCfg.dataDir} \
      ${lib.escapeShellArg "${chCfg.dataDir}/data"} \
      ${lib.escapeShellArg "${chCfg.dataDir}/logs"}
  '';

  mkMtlsProxyCaddyfile =
    {
      bindAddress ? mpCfg.bindAddress,
      port ? mpCfg.port,
      serverName ? mpCfg.serverName,
      upstreamAddress ? mpCfg.upstreamAddress,
      clickhouseUser ? mpCfg.clickhouseUser,
      allowedClientDnsSans ? mpCfg.allowedClientDnsSans,
      caCert ? lCfg.tls.caFile,
      serverCert ? lCfg.tls.certFile,
      serverKey ? lCfg.tls.keyFile,
    }:
    assert lib.assertMsg (
      allowedClientDnsSans != [ ]
    ) "monitoring.logs.clickhouse.mtlsProxy.allowedClientDnsSans must not be empty.";
    ''
      {
        admin off
        auto_https off
      }

      https://${serverName}:${toString port} {
        bind ${bindAddress}
        tls ${serverCert} ${serverKey} {
          client_auth {
            mode require_and_verify
            trust_pool file {
              pem_file ${caCert}
            }
          }
        }

        @allowed_client vars {http.request.tls.client.san.dns_names.0} ${lib.concatStringsSep " " allowedClientDnsSans}
        handle @allowed_client {
          @forbidden_method not method GET POST HEAD
          handle @forbidden_method {
            respond "Method Not Allowed\n" 405
          }

          @has_user_param query user=*
          handle @has_user_param {
            respond "Forbidden: explicit ClickHouse user query parameter is not allowed\n" 403
          }

          @has_password_param query password=*
          handle @has_password_param {
            respond "Forbidden: explicit ClickHouse password query parameter is not allowed\n" 403
          }

          reverse_proxy ${upstreamAddress} {
            header_up -Authorization
            header_up -X-ClickHouse-Key
            header_up -X-ClickHouse-Quota
            header_up X-ClickHouse-User ${clickhouseUser}
          }
        }

        handle {
          respond "Forbidden: client certificate SAN not authorized\n" 403
        }
      }
    '';

  checkMtlsProxyCaddyfile =
    pkgs.writeText "clickhouse-mtls-proxy-check.Caddyfile"
      (mkMtlsProxyCaddyfile {
        bindAddress = "127.0.0.1";
        port = mpCfg.port;
        serverName = "monitor.internal";
        allowedClientDnsSans = [ "client.internal" ];
        caCert = "/run/secrets/log-tls/ca.crt";
        serverCert = "/run/secrets/log-tls/server.crt";
        serverKey = "/run/secrets/log-tls/server.key";
      });
in
{
  options.monitoring.logs = {
    enable = lib.mkEnableOption "centralized log ingestion pipeline (Vector mTLS -> ClickHouse)" // {
      default = true;
    };
    vectorTomlFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Host path to Vector config mounted read-only into `vector.service` (required when monitoring.logs.enable is true).";
    };
    tls = {
      caFile = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Host path to the mTLS CA certificate mounted into log ingestion and ClickHouse mTLS proxy.";
      };
      certFile = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Host path to the mTLS server certificate.";
      };
      keyFile = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Host path to the mTLS server private key.";
      };
    };
    repositoriesCsvFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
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
        default = "/var/lib/monitoring/clickhouse";
        description = "Host directory storing ClickHouse data/ and logs/.";
      };
      configDir = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = "Directory of ClickHouse server XML fragments mounted to /etc/clickhouse-server/config.d.";
      };
      usersDir = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = "Directory of ClickHouse user/profile XML fragments mounted to /etc/clickhouse-server/users.d.";
      };
      initDbDir = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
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
        description = "systemd cgroup MemoryMax for the ClickHouse container.";
      };
      cpuQuota = lib.mkOption {
        type = lib.types.str;
        default = "400%";
        description = "systemd cgroup CPUQuota for the ClickHouse container.";
      };

      mtlsProxy = {
        enable = lib.mkEnableOption "L7 Caddy mTLS reverse proxy exposing read-only ClickHouse HTTP API to authorized mirror clients";
        package = lib.mkOption {
          type = lib.types.package;
          default = pkgs.caddy;
          defaultText = lib.literalExpression "pkgs.caddy";
          description = "Caddy package used for clickhouse-mtls-proxy.service.";
        };
        bindAddress = lib.mkOption {
          type = lib.types.str;
          default = "127.0.0.1";
          description = "Private IP address bound by the ClickHouse mTLS proxy.";
        };
        port = lib.mkOption {
          type = lib.types.port;
          default = 8443;
          description = "TCP port bound by the ClickHouse mTLS proxy.";
        };
        serverName = lib.mkOption {
          type = lib.types.str;
          default = "monitor.internal";
          description = "TLS server name (matching the monitoring host's mTLS server certificate SAN).";
        };
        upstreamAddress = lib.mkOption {
          type = lib.types.str;
          default = "127.0.0.1:8123";
          description = "Loopback ClickHouse HTTP endpoint proxied behind mTLS.";
        };
        clickhouseUser = lib.mkOption {
          type = lib.types.str;
          default = "backfill";
          description = "Read-only ClickHouse user injected via X-ClickHouse-User after stripping caller credentials.";
        };
        allowedClientDnsSans = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "Allowlisted client certificate DNS SANs permitted to query ClickHouse through the mTLS proxy.";
        };
        configFile = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Runtime host path to the rendered Caddyfile consumed by clickhouse-mtls-proxy.service (required when mtlsProxy.enable is true).";
        };
        renderCaddyfile = lib.mkOption {
          type = lib.types.functionTo lib.types.str;
          readOnly = true;
          default = mkMtlsProxyCaddyfile;
          description = "Pure renderer producing clickhouse-mtls-proxy Caddyfile text for runtime template providers.";
        };
        generatedConfig = lib.mkOption {
          type = lib.types.path;
          readOnly = true;
          default = checkMtlsProxyCaddyfile;
          description = "Synthetic check Caddyfile for clickhouse-mtls-proxy.service validation.";
        };
      };
    };
  };

  config = lib.mkIf (cfg.enable && lCfg.enable) {
    assertions = [
      {
        assertion = lCfg.vectorTomlFile != null;
        message = "monitoring.logs.vectorTomlFile must be set when monitoring.logs.enable is true.";
      }
      {
        assertion = lCfg.repositoriesCsvFile != null;
        message = "monitoring.logs.repositoriesCsvFile must be set when monitoring.logs.enable is true.";
      }
      {
        assertion = lCfg.tls.caFile != null && lCfg.tls.certFile != null && lCfg.tls.keyFile != null;
        message = "monitoring.logs.tls.{caFile,certFile,keyFile} must all be set when monitoring.logs.enable is true.";
      }
      {
        assertion = chCfg.configDir != null && chCfg.usersDir != null && chCfg.initDbDir != null;
        message = "monitoring.logs.clickhouse.{configDir,usersDir,initDbDir} must all be set when monitoring.logs.enable is true.";
      }
    ]
    ++ lib.optionals mpCfg.enable [
      {
        assertion = mpCfg.configFile != null;
        message = "monitoring.logs.clickhouse.mtlsProxy.configFile must be set when mtlsProxy.enable is true.";
      }
      {
        assertion = mpCfg.clickhouseUser != "default";
        message = "monitoring.logs.clickhouse.mtlsProxy.clickhouseUser must use a dedicated read-only ClickHouse user, not 'default'.";
      }
    ];

    systemd.services = lib.optionalAttrs mpCfg.enable {
      clickhouse-mtls-proxy = {
        description = "Caddy L7 mTLS reverse proxy for read-only ClickHouse queries";
        wantedBy = [ "system-manager.target" ];
        after = [
          "network-online.target"
          "clickhouse.service"
        ]
        ++ config.runtimeFiles.readyUnits;
        wants = [
          "network-online.target"
          "clickhouse.service"
        ]
        ++ config.runtimeFiles.readyUnits;
        serviceConfig = {
          Type = "simple";
          Environment = [
            "HOME=/tmp"
            "XDG_DATA_HOME=/tmp"
            "XDG_CONFIG_HOME=/tmp"
          ];
          ExecStart = "${lib.getExe mpCfg.package} run --config ${mpCfg.configFile} --adapter caddyfile";
          Restart = "always";
          RestartSec = "5s";
          MemoryMax = "256M";
          CPUQuota = "100%";
          PrivateTmp = true;
          ProtectHome = true;
          ProtectSystem = "strict";
          NoNewPrivileges = true;
        };
      };
    };
    virtualisation.quadlet.containers = {
      clickhouse = quadletLib.withPullProxy mihomoCfg {
        containerConfig = {
          ContainerName = "${cfg.containerPrefix}-clickhouse";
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
        // lib.optionalAttrs (chCfg.publishPorts != [ ]) {
          PublishPort = chCfg.publishPorts;
        };
        serviceConfig = {
          Restart = "always";
          MemoryMax = chCfg.memoryMax;
          CPUQuota = chCfg.cpuQuota;
          ExecStartPre = [ "${prepareClickhouseDirs}" ];
        };
      };

      vector = quadletLib.withPullProxy mihomoCfg {
        unitConfig = {
          After = config.runtimeFiles.readyUnits ++ [ "clickhouse.service" ];
          Wants = config.runtimeFiles.readyUnits ++ [ "clickhouse.service" ];
        };
        containerConfig = {
          ContainerName = "${cfg.containerPrefix}-vector";
          Image = nixLib.images.vector;
          Exec = "--config /etc/vector/vector.toml";
          Network = [ nets.pg.ref ];
          NetworkAlias = [ "vector" ];
          Volume = [
            "${lCfg.vectorTomlFile}:/etc/vector/vector.toml:ro"
            "${lCfg.repositoriesCsvFile}:/etc/vector/repositories.csv:ro"
            "${vols.vector.ref}:/var/lib/vector"
            "${lCfg.tls.caFile}:/etc/vector/tls/ca.crt:ro"
            "${lCfg.tls.certFile}:/etc/vector/tls/server.crt:ro"
            "${lCfg.tls.keyFile}:/etc/vector/tls/server.key:ro"
          ];
          Ulimit = [ "nofile=65536:131072" ];
          LogDriver = "journald";
        }
        // lib.optionalAttrs (lCfg.publishPorts != [ ]) {
          PublishPort = lCfg.publishPorts;
        };
        serviceConfig = {
          Restart = "always";
          MemoryMax = "1G";
          CPUQuota = "200%";
        };
      };
    };
  };
}
