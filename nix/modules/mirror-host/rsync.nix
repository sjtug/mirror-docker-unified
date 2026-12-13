# PostgreSQL backing store and rsyncd daemon Quadlet containers.
{
  config,
  lib,
  pkgs,
  mirrorImages,
  nixLib,
  ...
}:
let
  cfg = config.mirror;
  quadletCfg = config.virtualisation.quadlet;
  quadletLib = nixLib.quadlet { inherit lib pkgs; };
  nets = quadletCfg.networks;
  mihomoCfg = config.services.mihomo;

  validatedRsyncdConf =
    pkgs.runCommand "rsyncd-${cfg.site}.conf"
      {
        nativeBuildInputs = [ pkgs.python3 ];
      }
      ''
        python3 - ${cfg.rsyncd.configFile} ${lib.escapeShellArg cfg.storage.containerDir} <<'PY'
        import posixpath
        import re
        import sys

        conf_path, container_dir = sys.argv[1], sys.argv[2]
        base = posixpath.normpath(container_dir)
        section = "<global>"
        path_count = 0
        errors = []

        with open(conf_path, encoding="utf-8") as fp:
            for lineno, raw_line in enumerate(fp, 1):
                stripped = raw_line.strip()
                if not stripped or stripped.startswith("#") or stripped.startswith(";"):
                    continue
                sec_match = re.match(r"^\[([^\]]+)\]$", stripped)
                if sec_match:
                    section = sec_match.group(1)
                    continue
                key_match = re.match(r"^path\s*=\s*(.+)$", stripped)
                if key_match:
                    path_count += 1
                    value = key_match.group(1).strip()
                    if len(value) >= 2 and value[0] == value[-1] and value[0] in ('"', "'"):
                        value = value[1:-1]
                    norm = posixpath.normpath(value)
                    if not value.startswith("/") or not (norm == base or norm.startswith(f"{base}/")):
                        errors.append(f"line {lineno} [{section}]: path={value!r} outside {base!r}")

        if path_count == 0:
            errors.append("no 'path =' module entries found in rsyncd.conf")

        if errors:
            raise SystemExit(
                f"rsyncd.conf storage check failed for {conf_path}:\n  " + "\n  ".join(errors)
            )
        PY
        cp ${cfg.rsyncd.configFile} "$out"
      '';
in
{
  options.mirror = {
    postgres = {
      enable = lib.mkEnableOption "PostgreSQL backing store container" // {
        default = true;
      };
      image = lib.mkOption {
        type = lib.types.str;
        default = "docker.io/postgres:15-alpine";
        description = "OCI container image used for the PostgreSQL backing store.";
      };
      configFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = "Path to the host's postgresql.conf (required when postgres.enable is true).";
      };
      dataDir = lib.mkOption {
        type = lib.types.str;
        default = "${cfg.dataDir}/postgres-data";
        defaultText = lib.literalExpression ''"''${config.mirror.dataDir}/postgres-data"'';
        description = "Host path for PostgreSQL data directory.";
      };
      environmentFile = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Host path to PostgreSQL environment file (required when postgres.enable is true).";
      };
      memoryMax = lib.mkOption {
        type = lib.types.str;
        default = "30G";
      };
    };

    rsyncd = {
      configFile = lib.mkOption {
        type = lib.types.path;
        description = "Path to the host's rsyncd.conf.";
      };
      motdFile = lib.mkOption {
        type = lib.types.path;
        description = "Path to the host's rsyncd MOTD file.";
      };
      enableIpv6 = lib.mkOption {
        type = lib.types.bool;
        default = cfg.ipv6ServiceNet.enableIpv6;
        defaultText = lib.literalExpression "config.mirror.ipv6ServiceNet.enableIpv6";
        description = "Attach rsyncd to the dual-stack ipv6-service-net so Netavark publishes TCP 873 over both IPv4 and IPv6.";
      };
      ioLimits = lib.mkOption {
        type = lib.types.attrsOf lib.types.anything;
        default = { };
        description = "Optional systemd [Service] cgroup I/O limits for rsyncd.";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = !cfg.postgres.enable || cfg.postgres.configFile != null;
        message = "mirror.postgres.configFile must be set when mirror.postgres.enable is true.";
      }
      {
        assertion = !cfg.postgres.enable || cfg.postgres.environmentFile != null;
        message = "mirror.postgres.environmentFile must be set when mirror.postgres.enable is true.";
      }
    ];

    systemd.tmpfiles.rules = lib.optionals cfg.postgres.enable [
      # Alpine postgres:15-alpine runs as uid=70(postgres) gid=70(postgres).
      "d ${cfg.postgres.dataDir} 0700 70 70 -"
    ];

    virtualisation.quadlet.containers =
      lib.optionalAttrs cfg.postgres.enable {
        postgres = quadletLib.withPullProxy mihomoCfg {
          unitConfig = lib.optionalAttrs (config.runtimeFiles.readyUnits != [ ]) {
            After = config.runtimeFiles.readyUnits;
            Wants = config.runtimeFiles.readyUnits;
          };
          containerConfig = {
            ContainerName = "${cfg.site}-postgres";
            Image = cfg.postgres.image;
            Network = [ nets.postgres-net.ref ];
            NetworkAlias = [ "postgres" ];
            EnvironmentFile = [ cfg.postgres.environmentFile ];
            Volume = [
              "${cfg.postgres.configFile}:/etc/postgresql/postgresql.conf:ro"
              "${cfg.postgres.dataDir}:/var/lib/postgresql/data"
            ];
            ShmSize = "5g";
            Ulimit = quadletLib.defaultUlimits;
            LogDriver = "journald";
          };
          serviceConfig = {
            Restart = "always";
          }
          // quadletLib.mkMemLimits { memoryMax = cfg.postgres.memoryMax; };
        };
      }
      // {
        rsyncd =
          lib.recursiveUpdate (quadletLib.withNix2ContainerImage quadletCfg.podman mirrorImages.rsyncd)
            {
              containerConfig = {
                ContainerName = "${cfg.site}-rsyncd";
                PublishPort = [ "873:873" ];
                Volume = [
                  "${validatedRsyncdConf}:/etc/rsyncd.conf:ro"
                  "${cfg.storage.hostDir}:${cfg.storage.containerDir}:ro"
                  "${cfg.rsyncd.motdFile}:/etc/rsync/motd:ro"
                ];
                LogDriver = "journald";
              }
              // lib.optionalAttrs cfg.rsyncd.enableIpv6 {
                Network = [ nets.ipv6-service-net.ref ];
                NetworkAlias = [ "rsyncd" ];
              };
              serviceConfig = {
                Restart = "always";
              }
              // cfg.rsyncd.ioLimits;
            };
      };
  };
}
