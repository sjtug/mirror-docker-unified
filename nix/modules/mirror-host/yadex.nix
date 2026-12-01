# ustclug/yadex directory index responder Quadlet container.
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
  yCfg = cfg.yadex;
  quadletCfg = config.virtualisation.quadlet;
  quadletLib = nixLib.quadlet { inherit lib pkgs; };
  nets = quadletCfg.networks;

  tomlFormat = pkgs.formats.toml { };

  configToml = tomlFormat.generate "yadex-${cfg.site}.toml" {
    network = {
      address = yCfg.listenAddress;
      port = yCfg.port;
    };
    template = {
      index_file = "index.html";
    };
    service = {
      limit = yCfg.limit;
      root = cfg.storage.containerDir;
      security = yCfg.security;
      template_index = true;
      json_api = false;
    };
  };

  generatedConfigDir = pkgs.runCommand "yadex-etc-${cfg.site}" { } ''
    mkdir -p "$out"
    cp ${configToml} "$out/config.toml"
    cp ${yCfg.templateFile} "$out/index.html"
  '';
in
{
  options.mirror.yadex = {
    enable = lib.mkEnableOption "yadex directory index responder container" // {
      default = true;
    };

    package = lib.mkOption {
      type = lib.types.package;
      default = mirrorPackages.yadex;
      description = "yadex package providing the default HTML template.";
    };

    listenAddress = lib.mkOption {
      type = lib.types.str;
      default = "::";
      description = "Bind address inside the container (`::` listens dual-stack on ipv6-service-net).";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 8880;
      description = "TCP port listened on by yadex inside the service network.";
    };

    limit = lib.mkOption {
      type = lib.types.ints.unsigned;
      default = 1000;
      description = "Maximum directory entries read/rendered per directory listing (0 = unlimited).";
    };

    security = lib.mkOption {
      type = lib.types.enum [
        "path"
        "chroot"
        "landlock"
        "none"
      ];
      default = "path";
      description = ''
        yadex filesystem confinement mode:
        - `path`: openat2(2) RESOLVE_BENEATH | RESOLVE_NO_MAGICLINKS (requires Linux >= 5.6; default).
        - `chroot`: chroot(2) into `mirror.storage.containerDir` (use on pre-5.6 kernels such as AlmaLinux 8).
        - `landlock`: Landlock ABI v6 (requires Linux >= 6.12).
        - `none`: no extra confinement beyond the read-only container mount.
      '';
    };

    templateFile = lib.mkOption {
      type = lib.types.path;
      default = yCfg.package.defaultTemplate;
      defaultText = lib.literalExpression "config.mirror.yadex.package.defaultTemplate";
      description = "Handlebars HTML template rendered by yadex for directory index pages.";
    };

    memoryMax = lib.mkOption {
      type = lib.types.str;
      default = "512M";
    };

    generatedConfigDir = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      default = generatedConfigDir;
      description = "Build-time generated `/etc/yadex` directory containing `config.toml` and `index.html`.";
    };
  };

  config = lib.mkIf (cfg.enable && yCfg.enable) {
    virtualisation.quadlet.containers.yadex =
      lib.recursiveUpdate (quadletLib.withNix2ContainerImage quadletCfg.podman mirrorImages.yadex)
        {
          containerConfig = {
            ContainerName = "${cfg.site}-yadex";
            Network = [ nets.ipv6-service-net.ref ];
            NetworkAlias = [ "yadex" ];
            Volume = [
              "${yCfg.generatedConfigDir}:/etc/yadex:ro"
              "${cfg.storage.hostDir}:${cfg.storage.containerDir}:ro"
            ];
            Ulimit = quadletLib.defaultUlimits;
            LogDriver = "journald";
          }
          // lib.optionalAttrs (yCfg.security == "chroot") {
            AddCapability = [ "CAP_SYS_CHROOT" ];
          };
          serviceConfig = {
            Restart = "always";
          }
          // quadletLib.mkMemLimits { memoryMax = yCfg.memoryMax; };
        };
  };
}
