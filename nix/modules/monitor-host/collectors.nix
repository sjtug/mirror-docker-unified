# Native systemd textfile collector for g-storage iSCSI target (kernel LIO / legacy tgt) and backing-store health.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.monitor.gStorage;
  cCfg = cfg.collectors;

  # Collector script reads kernel LIO configfs (or falls back to host `tgtadm`)
  # and invokes host `systemctl` alongside standard coreutils/util-linux tools,
  # so we append Nix tools while preserving system PATH.
  tgtCollector = pkgs.writeShellScript "mirror-monitor-collect-g-storage" ''
    export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${
      lib.makeBinPath [
        pkgs.coreutils
        pkgs.gnugrep
        pkgs.gawk
        pkgs.util-linux
      ]
    }"
    exec ${pkgs.bash}/bin/bash ${cCfg.tgtCollectorScript} "$@"
  '';
in
{
  options.monitor.gStorage.collectors = {
    tgtCollectorScript = lib.mkOption {
      type = lib.types.path;
      description = "Path to mirror-monitor-collect-g-storage.sh.";
    };
    targetIqn = lib.mkOption {
      type = lib.types.str;
      default = "iqn.2025-05.cn.edu.sjtu.mirror:storage.data55t";
      description = "Expected iSCSI target IQN checked by the g-storage storage collector.";
    };
    backingStore = lib.mkOption {
      type = lib.types.str;
      default = "/dev/sdc1";
      description = "Expected block device backing the iSCSI LUN.";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.services.mirror-monitor-g-storage-textfile = {
      description = "Collect g-storage iSCSI target (LIO/tgt) and backing-store health metrics for node_exporter";
      restartIfChanged = false;
      wants = [ "network-online.target" ];
      after = [
        "network-online.target"
        "rtslib-fb-targetctl.service"
        "target.service"
        "tgt.service"
      ];
      environment = {
        MIRROR_MONITOR_TEXTFILE_DIR = cfg.textfileCollectorDir;
        MIRROR_STORAGE_TARGET_IQN = cCfg.targetIqn;
        MIRROR_STORAGE_BACKING_STORE = cCfg.backingStore;
      };
      serviceConfig = {
        Type = "oneshot";
        EnvironmentFile = "-/etc/mirror-monitor/g-storage.env";
        ExecStart = "${tgtCollector}";
      };
    };

    systemd.timers.mirror-monitor-g-storage-textfile = {
      description = "Run g-storage iSCSI target/backing-store health collector every minute";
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
}
