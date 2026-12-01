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
    builtins.toJSON {
      input = "${cfg.sisyphus.configFile}";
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

    bind = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "0.0.0.0:8000" ];
    };

    s3Url = lib.mkOption {
      type = lib.types.str;
      default = "https://s3.jcloud.sjtu.edu.cn";
    };

    s3Region = lib.mkOption {
      type = lib.types.str;
      default = "sjtug";
    };

    databaseUrl = lib.mkOption {
      type = lib.types.str;
      default = "postgres://rsync-sjtug@postgres/rsync-sjtug";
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
      description = "Optional static endpoints merged on top of endpoints discovered in config.toml.";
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
    virtualisation.quadlet.containers.rsync-gateway =
      lib.recursiveUpdate (quadletLib.withNix2ContainerImage quadletCfg.podman mirrorImages.rsync-gateway)
        {
          unitConfig = {
            After = [ "sops-install-secrets.service" ];
            Wants = [ "sops-install-secrets.service" ];
          };
          containerConfig = {
            ContainerName = "${cfg.site}-rsync-gateway";
            Network = [
              nets.ipv6-service-net.ref
              nets.postgres-net.ref
            ];
            NetworkAlias = [ "rsync-gateway" ];
            EnvironmentFile = [
              config.sops.secrets."mirror/mirror-intel.env".path
              config.sops.secrets."mirror/pg.env".path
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
