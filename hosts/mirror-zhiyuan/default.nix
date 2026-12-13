# system-manager host profile for `mirror-zhiyuan` (mirrors.sjtug.sjtu.edu.cn).
{ self, ... }:
{
  imports = [
    self.systemManagerModules.common
    self.systemManagerModules.mirror-host
    ../_fleet/full-mirror.nix
  ];

  # Host runs Fedora Linux 44; system-manager defaults to nixos/ubuntu/debian only.
  system-manager.allowAnyDistro = true;

  # Fedora 44 builds pam_env with libeconf, which reads /etc/environment.d/*.conf
  # without ${VAR} expansion, leaving literal `${PATH}` in PAM sessions and breaking
  # sudo/SSH PATH (see numtide/system-manager#541, PR #576, Red Hat Bugzilla #2547203).
  environment.etc."environment.d/10-system-manager.conf".enable = false;

  services.mihomo.enable = true;

  mirror = {
    enable = true;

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

    caddy.memoryMax = "30G";

    kaliPush.enable = true;

    postgres = {
      configFile = ./postgresql.conf;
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

    mirrorIntel = {
      # cgroup v2 charges tmpfs shmem pages to mirror-intel.service; keep 4G
      # app headroom above the 16G scratch tmpfs (host has 46 GiB RAM).
      memoryMax = "20G";
      cacheTmpfs = {
        enable = true;
        size = "16G";
      };
    };
  };
}
