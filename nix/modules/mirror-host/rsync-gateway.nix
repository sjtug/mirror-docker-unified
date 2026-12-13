# rsync-gateway config generator and Quadlet container module.
#
# Generates `/app/config.toml` directly from `mirror.sisyphus.configFile` at Nix
# build time using the packaged `gateway-gen` CLI.
{
  config,
  lib,
  pkgs,
  mirrorImages,
  mirrorPackages,
  nixLib,
  ...
}:
let
  cfg = config.mirror;
  gCfg = cfg.rsyncGateway;
  quadletCfg = config.virtualisation.quadlet;
  quadletLib = nixLib.quadlet { inherit lib pkgs; };
  nets = quadletCfg.networks;

  specJson = pkgs.writeText "rsync-gateway-spec-${cfg.site}.json" (
    builtins.toJSON (
      {
        input = "${cfg.sisyphus.configFile}";
        default_s3_bucket = cfg.storage.s3.bucket;
        bind = gCfg.bind;
        s3_url = gCfg.s3Url;
        s3_region = gCfg.s3Region;
        database_url = gCfg.databaseUrl;
        log = {
          format = gCfg.log.format;
          target = gCfg.log.target;
        };
        extra_endpoints = gCfg.extraEndpoints;
      }
      // lib.optionalAttrs (cfg.sisyphus.templatesFile != null) {
        templates = "${cfg.sisyphus.templatesFile}";
      }
    )
  );

  generatedConfig = pkgs.runCommand "rsync-gateway-${cfg.site}.toml" { } ''
    ${lib.getExe gCfg.generatorPackage} --spec ${specJson} -o "$out"
  '';
in
{
  options.mirror.rsyncGateway = {
    enable = lib.mkEnableOption "rsync-gateway container" // {
      default = true;
    };
    generatorPackage = lib.mkOption {
      type = lib.types.package;
      default = mirrorPackages.gateway-gen;
      description = "Packaged gateway-gen CLI used to render rsync-gateway.toml.";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 8000;
      description = "TCP port listened on inside the rsync-gateway container.";
    };

    bind = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "0.0.0.0:${toString gCfg.port}" ];
      defaultText = lib.literalExpression ''[ "0.0.0.0:''${toString config.mirror.rsyncGateway.port}" ]'';
    };

    s3Url = lib.mkOption {
      type = lib.types.str;
      default = cfg.storage.s3.endpoint;
      defaultText = lib.literalExpression "config.mirror.storage.s3.endpoint";
    };

    s3Region = lib.mkOption {
      type = lib.types.str;
      default = cfg.storage.s3.name;
      defaultText = lib.literalExpression "config.mirror.storage.s3.name";
    };

    databaseUrl = lib.mkOption {
      type = lib.types.str;
      default = "postgres://rsync@postgres/rsync";
    };

    log = {
      format = lib.mkOption {
        type = lib.types.str;
        default = "json";
      };
      target = lib.mkOption {
        type = lib.types.str;
        default = "stderr";
        description = "Log destination (`stderr` -> journald -> mirror-log-shipper, or a `tcp://...` URL).";
      };
    };

    extraEndpoints = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            namespace = lib.mkOption { type = lib.types.str; };
            s3_bucket = lib.mkOption { type = lib.types.str; };
            s3_prefix = lib.mkOption { type = lib.types.str; };
          };
        }
      );
      default = { };
      description = "Optional static endpoints merged on top of endpoints discovered in config.kdl.";
    };

    s3EnvironmentFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = cfg.storage.s3.environmentFile;
      defaultText = lib.literalExpression "config.mirror.storage.s3.environmentFile";
      description = "Runtime host path to a dotenv file containing S3 credentials.";
    };

    pgEnvironmentFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = cfg.postgres.environmentFile;
      defaultText = lib.literalExpression "config.mirror.postgres.environmentFile";
      description = "Runtime host path to a dotenv file containing PostgreSQL credentials.";
    };

    memoryMax = lib.mkOption {
      type = lib.types.str;
      default = "5G";
    };

    generatedConfig = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      default = generatedConfig;
      description = "Build-time generated rsync-gateway TOML config derivation.";
    };
  };

  config = lib.mkIf (cfg.enable && gCfg.enable) {
    assertions = [
      {
        assertion = cfg.postgres.enable;
        message = "mirror.postgres.enable must be true when mirror.rsyncGateway.enable is true.";
      }
      {
        assertion = gCfg.pgEnvironmentFile != null;
        message = "mirror.rsyncGateway.pgEnvironmentFile (or mirror.postgres.environmentFile) must be set when mirror.rsyncGateway.enable is true.";
      }
      {
        assertion = gCfg.s3EnvironmentFile != null;
        message = "mirror.rsyncGateway.s3EnvironmentFile (or mirror.storage.s3.environmentFile) must be set when mirror.rsyncGateway.enable is true.";
      }
    ];

    virtualisation.quadlet.containers.rsync-gateway =
      lib.recursiveUpdate (quadletLib.withNix2ContainerImage quadletCfg.podman mirrorImages.rsync-gateway)
        {
          unitConfig = {
            After = config.runtimeFiles.readyUnits ++ [ "postgres.service" ];
            Wants = config.runtimeFiles.readyUnits ++ [ "postgres.service" ];
          };
          containerConfig = {
            ContainerName = "${cfg.site}-rsync-gateway";
            Network = [
              nets.ipv6-service-net.ref
              nets.postgres-net.ref
            ];
            NetworkAlias = [ "rsync-gateway" ];
            EnvironmentFile = [
              gCfg.s3EnvironmentFile
              gCfg.pgEnvironmentFile
            ];
            Environment = {
              RUST_LOG = "info";
              RUST_BACKTRACE = "1";
            };
            Volume = [
              "${gCfg.generatedConfig}:/app/config.toml:ro"
            ];
            Ulimit = quadletLib.defaultUlimits;
            LogDriver = "journald";
          };
          serviceConfig = {
            Restart = "always";
          }
          // quadletLib.mkMemLimits { memoryMax = gCfg.memoryMax; };
        };
  };
}
