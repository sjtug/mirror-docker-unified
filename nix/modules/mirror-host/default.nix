# Parameterized system-manager + Quadlet module for SJTUG mirror hosts
# (`mirror-siyuan`, `mirror-zhiyuan`, and `mirror-ftp`).
{
  config,
  lib,
  nixLib,
  ...
}:
let
  cfg = config.mirror;
in
{
  imports = nixLib.scanPaths ./.;

  options.mirror = {
    enable = lib.mkEnableOption "SJTUG mirror host stack";

    site = lib.mkOption {
      type = lib.types.enum [
        "siyuan"
        "zhiyuan"
        "ftp"
      ];
      description = "Mirror site identifier.";
    };

    domain = lib.mkOption {
      type = lib.types.str;
      description = "Primary public domain (used for MIRROR_CLONE_SITE).";
    };

    dataDir = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/mirror";
      description = "Host root directory for mutable runtime state (caddy, well-known, sisyphus, vector).";
    };

    storage = {
      hostDir = lib.mkOption {
        type = lib.types.str;
        description = "Host directory containing mirrored repository directories.";
      };
      containerDir = lib.mkOption {
        type = lib.types.str;
        default = "/srv/mirror";
        description = "Mountpoint inside caddy/sisyphus/rsyncd containers for mirrored repositories.";
      };
      mountpoint = lib.mkOption {
        type = lib.types.str;
        default = cfg.storage.hostDir;
        defaultText = lib.literalExpression "config.mirror.storage.hostDir";
        description = "Host filesystem mountpoint backing mirrored storage (may be a parent of hostDir).";
      };
    };

    gaiConf = lib.mkOption {
      type = lib.types.path;
      default = nixLib.relativeToRoot "common/gai.conf";
      defaultText = lib.literalExpression ''nixLib.relativeToRoot "common/gai.conf"'';
      description = "Path to gai.conf mounted into sisyphus and mirror-intel containers.";
    };

    extraHosts = lib.mkOption {
      type = lib.types.attrsOf (lib.types.listOf lib.types.str);
      default =
        let
          # Fastly's GitHub CDN IPv6 anycast pool. Public DNS omits AAAA records
          # for these release-asset hostnames, but Fastly serves valid TLS +
          # HTTP/2 over IPv6 on all four addresses so large asset transfers can
          # bypass mihomo and use direct CERNET2 IPv6.
          fastlyGithubIpv6 = [
            "2606:50c0:8000::154"
            "2606:50c0:8001::154"
            "2606:50c0:8002::154"
            "2606:50c0:8003::154"
          ];
        in
        {
          "release-assets.githubusercontent.com" = fastlyGithubIpv6;
          "objects.githubusercontent.com" = fastlyGithubIpv6;
          "github-releases.githubusercontent.com" = fastlyGithubIpv6;
        };
      description = ''
        Declarative hostname -> IP address list injected via Quadlet `AddHost=`
        into egress-facing mirror containers (`sisyphus-sync@.service`, `mirror-intel`)
        and merged into `services.mihomo.extraHosts` when mihomo is enabled.
      '';
    };

    proxyBypassHosts = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = lib.unique (
        [
          "localhost"
          "127.0.0.1"
          "::1"
          "s3.jcloud.sjtu.edu.cn"
          "git.sjtu.edu.cn"
          "static.crates.io"
          "downloads.haskell.org"
        ]
        ++ lib.sort (a: b: a < b) (builtins.attrNames cfg.extraHosts)
      );
      defaultText = lib.literalExpression ''
        [ "localhost" "127.0.0.1" "::1" "s3.jcloud.sjtu.edu.cn" "git.sjtu.edu.cn" ]
        ++ builtins.attrNames config.mirror.extraHosts
      '';
      description = ''
        Hostnames exported in `NO_PROXY` / `no_proxy` inside `sisyphus-sync@.service`
        containers so internal SJTU endpoints and direct-IPv6 CDN hosts bypass
        `HTTP_PROXY` / `HTTPS_PROXY` even for proxied sync jobs.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    services.mihomo.extraHosts = lib.mkIf config.services.mihomo.enable (lib.mkDefault cfg.extraHosts);
    assertions =
      let
        isCleanAbsPath = p: lib.hasPrefix "/" p && !lib.hasSuffix "/" p;
      in
      [
        {
          assertion = isCleanAbsPath cfg.storage.hostDir;
          message = "mirror.storage.hostDir must be an absolute path without a trailing slash (got ${cfg.storage.hostDir}).";
        }
        {
          assertion = isCleanAbsPath cfg.storage.containerDir;
          message = "mirror.storage.containerDir must be an absolute path without a trailing slash (got ${cfg.storage.containerDir}).";
        }
        {
          assertion = isCleanAbsPath cfg.storage.mountpoint;
          message = "mirror.storage.mountpoint must be an absolute path without a trailing slash (got ${cfg.storage.mountpoint}).";
        }
        {
          assertion =
            cfg.storage.hostDir == cfg.storage.mountpoint
            || lib.hasPrefix "${cfg.storage.mountpoint}/" cfg.storage.hostDir;
          message = "mirror.storage.hostDir (${cfg.storage.hostDir}) must equal or sit inside mirror.storage.mountpoint (${cfg.storage.mountpoint}).";
        }
      ];

    systemd.tmpfiles.rules = [
      "d ${cfg.dataDir} 0755 root root -"
    ];
  };
}
