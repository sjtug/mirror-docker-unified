# system-manager host profile for `mirror-siyuan` (mirror.sjtu.edu.cn).
{
  nixLib,
  self,
  ...
}:
{
  imports = [
    self.systemManagerModules.common
    self.systemManagerModules.mirror-host
    ../_fleet/full-mirror.nix
    ./iscsi.nix
  ];

  # Debian 12 with `security=selinux` (permissive) ships `selinux-policy-default`,
  # which lacks `container_file_t` even though `lxc_contexts` references it;
  # Podman 6.1.4 then passes an invalid `context=...` mount option for container
  # `userdata/shm` tmpfs (`EINVAL`). Disable SELinux container labeling here.
  services.podman.disableSelinuxLabeling = true;

  services.mihomo.enable = true;

  # Zero-disk-risk compressed RAM swap safety valve (8 GiB zstd zram,
  # vm.swappiness=10, vm.page-cluster=0) for uncapped sync/host memory bursts
  # without touching the tight 100G root disk or 55T iSCSI LUN.
  services.zramSwap.enable = true;

  mirror = {
    enable = true;

    # ClickHouse on g-storage is the durable log store; keep systemd-journald in
    # tmpfs (`Storage=volatile`) so high-volume container/sync logs never hammer
    # the 100G virtual root disk (`/dev/vda1`).
    journald = {
      storage = "volatile";
      systemMaxUse = null;
      runtimeMaxUse = "512M";
    };

    storage = {
      mountpoint = "/mnt/data55T";
      hostDir = "/mnt/data55T/data";
    };

    secrets = {
      caddyEnv = ./secrets/caddy.sops.env;
      pgEnv = ./secrets/pg.sops.env;
      logClientCert = ./secrets/log-client.sops.crt;
      logClientKey = ./secrets/log-client.sops.key;
      archlinuxCnEnv = nixLib.relativeToRoot "secrets/mirrors/lug-secrets.sops.sh";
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
    };

    sisyphus = {
      concurrentLimit = 10;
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
      memoryMax = "12G";
    };

    rsyncd = {
      configFile = ./rsyncd.conf;
      motdFile = ./motd;
    };

    mirrorIntel = {
      # cgroup v2 charges tmpfs shmem pages to mirror-intel.service; keep 8G
      # app headroom above the 32G scratch tmpfs (host has 125 GiB RAM).
      memoryMax = "40G";
      cacheTmpfs = {
        enable = true;
        size = "32G";
      };
    };
  };
}
