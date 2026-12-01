# system-manager host profile for `mirror-siyuan` (mirror.sjtu.edu.cn).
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

  # Debian 12 with `security=selinux` (permissive) ships `selinux-policy-default`,
  # which lacks `container_file_t` even though `lxc_contexts` references it;
  # Podman 6.1.4 then passes an invalid `context=...` mount option for container
  # `userdata/shm` tmpfs (`EINVAL`). Disable SELinux container labeling here.
  environment.etc."containers/containers.conf" = {
    replaceExisting = true;
    text = ''
      [containers]
      label = false
    '';
  };

  # ClickHouse on g-storage is the durable log store; keep systemd-journald in
  # tmpfs (`Storage=volatile`) and stop forwarding to rsyslog so high-volume
  # container/sync logs never hammer the 100G virtual root disk (`/dev/vda1`).
  environment.etc."systemd/journald.conf.d/10-mirror-limits.conf" = {
    replaceExisting = true;
    text = ''
      [Journal]
      Storage=volatile
      ForwardToSyslog=no
      RuntimeMaxUse=512M
    '';
  };

  services.mihomo.enable = true;

  # Zero-disk-risk compressed RAM swap safety valve (8 GiB zstd zram,
  # vm.swappiness=10, vm.page-cluster=0) for uncapped sync/host memory bursts
  # without touching the tight 100G root disk or 55T iSCSI LUN.
  services.zramSwap = {
    enable = true;
    size = "8G";
    algorithm = "zstd";
    swappiness = 10;
  };

  mirror = {
    enable = true;
    site = "siyuan";
    domain = "mirror.sjtu.edu.cn";

    storage = {
      mountpoint = "/mnt/data55T";
      hostDir = "/mnt/data55T/data";
    };

    secrets = {
      caddyEnv = ./secrets/caddy.sops.env;
      pgEnv = ./secrets/pg.sops.env;
      logClientCert = ./secrets/log-client.sops.crt;
      logClientKey = ./secrets/log-client.sops.key;
      gcpCredentials = {
        sopsFile = ./secrets/gcp-pypi-stats.sops.json;
        containerFilename = "sjtug-pypi-stats-b7b67418e54a.json";
      };
      sshKeys = {
        github_ed25519 = ./secrets/github_ed25519.sops;
      };
    };

    networkMtu = 1450;
    ipv6ServiceNet = {
      enableIpv6 = true;
      subnets = [
        "172.30.0.0/16"
        "fd02::/64"
      ];
    };

    caddy = {
      memoryMax = "40G";
      goMemLimit = "40960MiB";
      extraVolumes = [
        "/etc/ssl/certs/ftp_sjtu:/etc/ssl/certs/ftp_sjtu:ro"
      ];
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
      # Cap aggregate sync write bandwidth on the 1 Gbps iSCSI LUN so web/git/rsync
      # readers keep ~40-55 MB/s headroom even with 10 concurrent sync workers.
      ioWeight = 50;
      ioWriteBandwidthMax = [
        "/dev/mapper/data55T 60M"
      ];
    };

    postgres = {
      configFile = ./postgresql.conf;
      dataDir = "${config.mirror.dataDir}/postgres-data";
      memoryMax = "12G";
    };

    rsyncd = {
      configFile = ./rsyncd.conf;
      motdFile = ./motd;
    };

    mirrorIntel.memoryMax = "15G";

    collectors = {
      enable = true;
      iscsiEnable = true;
      iscsiCollectorScript = ./mirror-siyuan-iscsi-metrics;
    };
  };
}
