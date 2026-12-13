# Edge observability containers: Vector access-log pipeline (mirrorz-log +
# repo metrics) and cAdvisor.
# (Host/container service logs, Caddy WAF logs, and Caddy access logs are
# shipped to central ClickHouse by the native `mirror-log-shipper.service`.)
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
in
{
  options.mirror = {
    vector = {
      enable = lib.mkEnableOption "edge Vector access-log and repo metrics pipeline" // {
        default = true;
      };
      configFile = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Host path to edge Vector `vector.yaml` (mounted read-only into `vector.service`; required when vector.enable is true).";
      };
      centralSinkFile = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Optional host path to edge Vector `central-sink.yaml` (mounted read-only into `vector.service`).";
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
        default = cfg.mirrorzTlsDir;
        defaultText = lib.literalExpression "config.mirror.mirrorzTlsDir";
        description = "Host directory holding Vector mTLS client credentials (ca.crt, client.crt, client.key).";
      };
      org = lib.mkOption {
        type = lib.types.str;
        default = "mirror";
        description = "Organization identifier exported as VECTOR_ORG in edge Vector events.";
      };
      centralForwarding = lib.mkOption {
        type = lib.types.enum [
          "disabled"
          "optional"
          "required"
        ];
        default = "disabled";
        description = ''
          Central mirrorz-log forwarding mode for edge Vector:
          - `"disabled"`: never load central-sink.yaml or forward logs externally (local repo metrics only).
          - `"optional"`: forward when centralSinkFile and mTLS credentials in tlsDir are present.
          - `"required"`: require centralSinkFile and mTLS credentials in tlsDir (fail closed if missing).
        '';
      };
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = lib.optionals cfg.vector.enable [
      {
        assertion = cfg.vector.configFile != null;
        message = "mirror.vector.configFile must be set when mirror.vector.enable is true.";
      }
      {
        assertion = cfg.vector.centralForwarding != "required" || cfg.vector.centralSinkFile != null;
        message = "mirror.vector.centralSinkFile must be set when mirror.vector.centralForwarding is \"required\".";
      }
    ];

    systemd.tmpfiles.rules = lib.optionals cfg.vector.enable (
      [ "d ${cfg.dataDir}/vector 0755 root root -" ]
      ++ lib.optional (
        cfg.vector.centralForwarding != "disabled" && cfg.mirrorzTls.caFile == null
      ) "d ${cfg.vector.tlsDir} 0755 root root -"
    );

    virtualisation.quadlet.containers =
      lib.optionalAttrs cfg.vector.enable {
        vector = quadletLib.withPullProxy mihomoCfg {
          unitConfig = lib.optionalAttrs (config.runtimeFiles.readyUnits != [ ]) {
            After = config.runtimeFiles.readyUnits;
            Wants = config.runtimeFiles.readyUnits;
          };
          containerConfig = {
            ContainerName = "${cfg.site}-vector";
            Image = nixLib.images.vector;
            Entrypoint = "/etc/vector/run.sh";
            User = "0:0";
            ReadOnly = true;
            NoNewPrivileges = true;
            DropCapability = [ "ALL" ];
            Network = [ nets.ipv6-service-net.ref ];
            NetworkAlias = [ "vector" ];
            Environment = {
              VECTOR_ORG = cfg.vector.org;
              VECTOR_SERVER = cfg.site;
              VECTOR_CENTRAL_FORWARDING_MODE = cfg.vector.centralForwarding;
            };
            Volume = [
              "${cfg.vector.configFile}:/etc/vector/vector.yaml:ro"
              "${cfg.vector.runScript}:/etc/vector/run.sh:ro"
              "${cfg.vector.repositoriesCsv}:/etc/vector/repositories.csv:ro"
              "${cfg.dataDir}/vector:/var/lib/vector"
              "${cfg.caddy.logDir}:/var/log/caddy:ro"
            ]
            ++ lib.optionals (cfg.vector.centralForwarding != "disabled") (
              if cfg.mirrorzTls.caFile != null then
                [
                  "${cfg.mirrorzTls.caFile}:/etc/mirrorz/vector/tls/ca.crt:ro"
                  "${cfg.mirrorzTls.certFile}:/etc/mirrorz/vector/tls/client.crt:ro"
                  "${cfg.mirrorzTls.keyFile}:/etc/mirrorz/vector/tls/client.key:ro"
                ]
              else
                [ "${cfg.vector.tlsDir}:/etc/mirrorz/vector/tls:ro" ]
            )
            ++ lib.optional (
              cfg.vector.centralForwarding != "disabled" && cfg.vector.centralSinkFile != null
            ) "${cfg.vector.centralSinkFile}:/etc/vector/central-sink.yaml:ro";
            Tmpfs = [ "/tmp:rw,noexec,nosuid,nodev,size=64m" ];
            StopTimeout = 30;
            Ulimit = [ "nofile=262144:262144" ];
            LogDriver = "journald";
          };
          serviceConfig = {
            Restart = "always";
          }
          // quadletLib.mkMemLimits { memoryMax = "2G"; };
        };
      }
      // {
        cadvisor = quadletLib.withPullProxy mihomoCfg {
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
          };
          serviceConfig = {
            Restart = "always";
          }
          // quadletLib.mkMemLimits { memoryMax = "2G"; };
        };
      };
  };
}
