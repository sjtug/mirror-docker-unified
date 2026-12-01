# system-manager host profile for `mirror-ftp` (ftp.sjtu.edu.cn).
{
  config,
  pkgs,
  self,
  ...
}:
let
  vsftpdCertSync = pkgs.writeShellScript "vsftpd-cert-sync" ''
    set -euo pipefail
    src_dir="${config.mirror.dataDir}/caddy/data/caddy/certificates/acme-v02.api.letsencrypt.org-directory/ftp.sjtu.edu.cn"
    src_crt="$src_dir/ftp.sjtu.edu.cn.crt"
    src_key="$src_dir/ftp.sjtu.edu.cn.key"
    dst_crt="/etc/pki/tls/certs/ftp.sjtu.edu.cn.cer"
    dst_key="/etc/pki/tls/private/ftp.sjtu.edu.cn.key"

    if [ ! -r "$src_crt" ] || [ ! -r "$src_key" ]; then
      echo "vsftpd-cert-sync: Caddy certificate not yet present at $src_crt; skipping"
      exit 0
    fi

    if ${pkgs.diffutils}/bin/cmp -s "$src_crt" "$dst_crt" && ${pkgs.diffutils}/bin/cmp -s "$src_key" "$dst_key"; then
      exit 0
    fi

    ${pkgs.coreutils}/bin/install -D -m 0644 "$src_crt" "$dst_crt"
    ${pkgs.coreutils}/bin/install -D -m 0600 "$src_key" "$dst_key"
    /usr/bin/systemctl try-restart vsftpd@vsftpd.service vsftpd@vsftpd_ipv6.service || true
    echo "vsftpd-cert-sync: updated vsftpd TLS certificate from Caddy and restarted vsftpd"
  '';
in
{
  imports = [
    self.systemManagerModules.common
    self.systemManagerModules.mirror-host
  ];

  # Host runs AlmaLinux 9.9; system-manager defaults to nixos/ubuntu/debian only.
  system-manager.allowAnyDistro = true;

  # AlmaLinux 9 runs SELinux in permissive mode; disable container SELinux
  # relabeling so bind mounts onto legacy `/home/ftp` and `/var/lib/mirror`
  # never fail on missing container_file_t contexts.
  environment.etc."containers/containers.conf" = {
    replaceExisting = true;
    text = ''
      [containers]
      label = false
    '';
  };

  # Stop journald from duplicating high-volume Podman container logs into
  # rsyslog (/var/log/messages) and cap on-disk journal usage on the 50G root disk.
  environment.etc."systemd/journald.conf.d/10-mirror-limits.conf" = {
    replaceExisting = true;
    text = ''
      [Journal]
      ForwardToSyslog=no
      SystemMaxUse=2G
    '';
  };

  services.mihomo.enable = true;

  services.nixMaintenance.daemonConfig = {
    allowedUsers = [
      "root"
      "@sudo"
      "@wheel"
    ];
    trustedUsers = [
      "root"
      "@sudo"
      "@wheel"
    ];
    substituters = [
      "https://mirror.sjtu.edu.cn/nix-channels/store?priority=30"
      "https://cache.nixos.org?priority=40"
    ];
  };

  mirror = {
    enable = true;
    site = "ftp";
    domain = "ftp.sjtu.edu.cn";

    storage = {
      mountpoint = "/home/ftp";
      hostDir = "/home/ftp";
    };

    # Static file mirror host: disable S3/PG/Git/frontend services.
    frontend.enable = false;
    gitBackend.enable = false;
    mirrorIntel.enable = false;
    rsyncGateway.enable = false;
    postgres.enable = false;

    secrets = {
      caddyEnv = ./secrets/caddy.sops.env;
      logClientCert = ./secrets/log-client.sops.crt;
      logClientKey = ./secrets/log-client.sops.key;
    };

    ipv6ServiceNet = {
      enableIpv6 = true;
      subnets = [
        "172.29.0.0/16"
        "fd03::/64"
      ];
    };

    caddy = {
      sites = {
        ftp = {
          bases = [
            "ftp.sjtu.edu.cn"
            "ftp6.sjtu.edu.cn"
          ];
          config = ./config.toml;
        };
      };
      siteOrder = [ "ftp" ];
      rootFileServer = true;
      httpRootFileServer = true;
      memoryMax = "30G";
      goMemLimit = "30720MiB";
      extraSiteNodes = [
        {
          name = "handle_path /sites/vault.centos.org/*";
          children = [
            {
              name = "reverse_proxy https://vault.centos.org";
              children = [
                "header_up Host vault.centos.org"
              ];
            }
          ];
        }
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

    sisyphus.configFile = ./config.toml;

    rsyncd = {
      configFile = ./rsyncd.conf;
      motdFile = ./motd;
    };

    # Uses the shared CN=sjtu mTLS identity in /etc/mirrorz/vector/tls
    # (also shared with ban-dream-mmdb.service).
    vector.requireCentralForwarding = true;

    collectors = {
      enable = true;
      iscsiEnable = false;
      extraRepoSizes = {
        "debian-archive" = "pub/.mirror2/archive.debian.org";
      };
    };
  };

  # Sync Caddy's renewed Let's Encrypt RSA4096 cert into /etc/pki/tls for vsftpd
  # (replaces legacy /root/.acme.sh webroot cron without colliding on HTTP-01).
  systemd.services.vsftpd-cert-sync = {
    description = "Sync Caddy TLS certificate to vsftpd";
    shipLogs = true;
    restartIfChanged = false;
    after = [ "caddy.service" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${vsftpdCertSync}";
    };
  };

  systemd.timers.vsftpd-cert-sync = {
    description = "Sync Caddy TLS certificate to vsftpd daily";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "5min";
      OnUnitActiveSec = "1d";
      Persistent = true;
    };
  };
}
