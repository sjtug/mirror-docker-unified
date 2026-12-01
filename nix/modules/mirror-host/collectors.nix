# Native systemd textfile collectors for host node_exporter on mirror hosts.
{
  config,
  lib,
  pkgs,
  mirrorPackages,
  ...
}:
let
  cfg = config.mirror;
  cCfg = cfg.collectors;

  # Collector reads sysfs/findmnt and queries host `systemctl`/`multipathd`/`dmsetup`
  # alongside standard coreutils/util-linux tools, so preserve host system PATH.
  siyuanIscsiCollector = pkgs.writeShellScript "mirror-siyuan-iscsi-metrics" ''
    export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${
      lib.makeBinPath [
        pkgs.coreutils
        pkgs.gnugrep
        pkgs.gawk
        pkgs.util-linux
      ]
    }"
    exec ${pkgs.bash}/bin/bash ${cCfg.iscsiCollectorScript} "$@"
  '';
in
{
  options.mirror.collectors = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Enable local node_exporter textfile collectors.";
    };
    localRepositoriesFile = lib.mkOption {
      type = lib.types.path;
      default = cfg.caddy.generated.localRepositoriesTxt;
      defaultText = lib.literalExpression "config.mirror.caddy.generated.localRepositoriesTxt";
      description = "Path to the host's local-repositories.txt manifest.";
    };
    repoSizeCollectorPackage = lib.mkOption {
      type = lib.types.package;
      default = mirrorPackages.mirror-repo-size-collector;
      defaultText = lib.literalExpression "mirrorPackages.mirror-repo-size-collector";
      description = "Packaged mirror-repo-size-collector CLI.";
    };
    repoSizeThreads = lib.mkOption {
      type = lib.types.ints.positive;
      default = 2;
      description = "Worker thread count passed to diskus via --threads.";
    };
    extraRepoSizes = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      description = "Additional non-top-level repository directories to track in mirror_repo_sizes.prom (mapping repo name to path relative to mirror.storage.hostDir).";
    };
    textfileDir = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/node_exporter/textfile_collector";
      description = "Host directory where node_exporter reads textfile collector .prom files.";
    };
    iscsiEnable = lib.mkEnableOption "mirror-siyuan local iSCSI/ext4 textfile collector";
    iscsiCollectorScript = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Path to mirror-siyuan-iscsi-metrics (required when iscsiEnable is true).";
    };
  };

  config = lib.mkIf (cfg.enable && cCfg.enable) {
    assertions = [
      {
        assertion = !cCfg.iscsiEnable || cCfg.iscsiCollectorScript != null;
        message = "mirror.collectors.iscsiCollectorScript must be set when mirror.collectors.iscsiEnable is true.";
      }
    ];

    systemd.tmpfiles.rules = [
      "d /etc/mirror-monitor 0755 root root -"
      "d ${cCfg.textfileDir} 0755 root root -"
    ];

    environment.etc."mirror-monitor/local-repositories.txt" = {
      replaceExisting = true;
      source = cCfg.localRepositoriesFile;
    };

    systemd.services = {
      mirror-repo-size-textfile = {
        description = "Collect mirror-${cfg.site} per-repository size metrics";
        shipLogs = true;
        restartIfChanged = false;
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.concatStringsSep " " (
            [
              (lib.getExe cCfg.repoSizeCollectorPackage)
              "--host"
              "mirror-${cfg.site}"
              "--data-dir"
              cfg.storage.hostDir
              "--repositories-file"
              "/etc/mirror-monitor/local-repositories.txt"
              "--output-dir"
              cCfg.textfileDir
              "--lock-dir"
              "/run/lock"
              "--threads"
              (toString cCfg.repoSizeThreads)
            ]
            ++ lib.concatLists (
              lib.mapAttrsToList (name: relPath: [
                "--extra-repo"
                (lib.escapeShellArg "${name}=${relPath}")
              ]) cCfg.extraRepoSizes
            )
          );
          TimeoutStartSec = "24h";
          Nice = 19;
          CPUSchedulingPolicy = "idle";
          IOSchedulingClass = "idle";
          MemoryMax = "128M";
          UMask = "0022";
          NoNewPrivileges = true;
          PrivateTmp = true;
          ProtectSystem = "strict";
          ProtectHome = !(lib.hasPrefix "/home/" cfg.storage.hostDir);
          ReadOnlyPaths = [
            cfg.storage.hostDir
            "/etc/mirror-monitor"
          ];
          ReadWritePaths = [
            cCfg.textfileDir
            "/run/lock"
          ];
        };
      };
    }
    // lib.optionalAttrs cCfg.iscsiEnable {
      mirror-siyuan-iscsi-textfile = {
        description = "Mirror siyuan iSCSI/multipath/ext4 textfile metrics";
        shipLogs = true;
        restartIfChanged = false;
        after = [
          "network.target"
          "iscsi.service"
          "multipathd.service"
        ];
        environment = {
          MIRROR_ISCSI_HOST_LABEL = "mirror-${cfg.site}";
          MIRROR_SIYUAN_TEXTFILE_DIR = cCfg.textfileDir;
          MIRROR_ISCSI_MOUNTPOINT = cfg.storage.mountpoint;
        };
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${siyuanIscsiCollector}";
        };
      };
    };

    systemd.timers = {
      mirror-repo-size-textfile = {
        description = "Collect mirror-${cfg.site} per-repository sizes daily";
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "10min";
          OnActiveSec = "10min";
          OnUnitActiveSec = "1d";
          RandomizedDelaySec = "30min";
          AccuracySec = "1min";
          Persistent = true;
        };
      };
    }
    // lib.optionalAttrs cCfg.iscsiEnable {
      mirror-siyuan-iscsi-textfile = {
        description = "Collect mirror-siyuan data55T mount and iSCSI metrics every minute";
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "1min";
          OnActiveSec = "1min";
          OnUnitActiveSec = "1min";
          RandomizedDelaySec = "10s";
          AccuracySec = "10s";
          Persistent = true;
        };
      };
    };
  };
}
