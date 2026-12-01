# system-manager host profile for `mirror-zhiyuan` (mirrors.sjtug.sjtu.edu.cn).
{
  config,
  self,
  ...
}:
{
  imports = [
    self.systemManagerModules.common
    self.systemManagerModules.mirror-host
    ../_full-mirror.nix
  ];

  # Host runs Fedora Linux 44; system-manager defaults to nixos/ubuntu/debian only.
  system-manager.allowAnyDistro = true;

  # Fedora 44 builds pam_env with libeconf, which reads /etc/environment.d/*.conf
  # without ${VAR} expansion, leaving literal `${PATH}` in PAM sessions and breaking
  # sudo/SSH PATH (see numtide/system-manager#541, PR #576, Red Hat Bugzilla #2547203).
  environment.etc."environment.d/10-system-manager.conf".enable = false;

  # Stop journald from duplicating high-volume Podman container logs into
  # rsyslog (/var/log/messages) and cap on-disk journal usage.
  environment.etc."systemd/journald.conf.d/10-mirror-limits.conf".text = ''
    [Journal]
    ForwardToSyslog=no
    SystemMaxUse=2G
  '';

  services.mihomo.enable = true;

  mirror = {
    enable = true;
    site = "zhiyuan";
    domain = "mirrors.sjtug.sjtu.edu.cn";

    storage.hostDir = "/mnt/data12T";

    secrets = {
      caddyEnv = ./secrets/caddy.sops.env;
      pgEnv = ./secrets/pg.sops.env;
      logClientCert = ./secrets/log-client.sops.crt;
      logClientKey = ./secrets/log-client.sops.key;
      sshKeys = {
        id_rsa_cran = ./secrets/id_rsa_cran.sops;
      };
    };

    ipv6ServiceNet = {
      enableIpv6 = true;
      subnets = [
        "172.19.0.0/16"
        "fd01::/80"
      ];
    };

    caddy = {
      memoryMax = "30G";
      plugins = {
        waf.enable = true;
        bandwidthQuota.enable = true;
        cerberus = {
          enable = true;
          difficulty = 14;
        };
      };
    };

    sisyphus = {
      configFile = ./config.toml;
      # Aggregate memory limit on sisyphus-sync.slice intentionally omitted by default:
      # per-job rlimit_mem and the admission controller manage capacity.
    };

    postgres = {
      configFile = ./postgresql.conf;
      # Store PostgreSQL on /var/lib/mirror (separate disk array from /mnt/data12T).
      dataDir = "${config.mirror.dataDir}/postgres-data";
      memoryMax = "10G";
    };

    rsyncd = {
      configFile = ./rsyncd.conf;
      motdFile = ./motd;
      ioLimits = {
        IOWeight = 10;
        IOReadBandwidthMax = "/dev/mapper/vg0-mirror.sjtug 10M";
        IOReadIOPSMax = "/dev/mapper/vg0-mirror.sjtug 20";
      };
    };

    mirrorIntel.memoryMax = "10G";

    collectors = {
      enable = true;
      iscsiEnable = false;
    };
  };
}
