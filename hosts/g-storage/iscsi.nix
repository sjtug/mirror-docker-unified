# Host-local iSCSI target (kernel LIO / legacy tgt) and backing-store health
# textfile collector for `g-storage`.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  tgtCollector = pkgs.writeShellScript "mirror-monitor-collect-g-storage" ''
    export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${
      lib.makeBinPath [
        pkgs.coreutils
        pkgs.gnugrep
        pkgs.gawk
        pkgs.util-linux
      ]
    }"
    exec ${pkgs.bash}/bin/bash ${./scripts/mirror-monitor-collect-g-storage.sh} "$@"
  '';
in
{
  sops.secrets = {
    "g-storage/iscsi-target-iqn" = {
      sopsFile = ./secrets/runtime.sops.yaml;
      format = "yaml";
      key = "MIRROR_STORAGE_TARGET_IQN";
    };
    "g-storage/iscsi-backing-store" = {
      sopsFile = ./secrets/runtime.sops.yaml;
      format = "yaml";
      key = "MIRROR_STORAGE_BACKING_STORE";
    };
  };

  sops.templates."g-storage-iscsi.env" = {
    content = ''
      MIRROR_STORAGE_TARGET_IQN=${config.sops.placeholder."g-storage/iscsi-target-iqn"}
      MIRROR_STORAGE_BACKING_STORE=${config.sops.placeholder."g-storage/iscsi-backing-store"}
    '';
    mode = "0400";
  };

  systemd.services.mirror-monitor-g-storage-textfile = {
    description = "Collect g-storage iSCSI target (LIO/tgt) and backing-store health metrics for node_exporter";
    restartIfChanged = false;
    wants = [ "network-online.target" ] ++ config.runtimeFiles.readyUnits;
    after = [
      "network-online.target"
      "rtslib-fb-targetctl.service"
      "target.service"
      "tgt.service"
    ]
    ++ config.runtimeFiles.readyUnits;
    environment = {
      MIRROR_MONITOR_TEXTFILE_DIR = config.services.nodeExporter.textfileDir;
    };
    serviceConfig = {
      Type = "oneshot";
      EnvironmentFile = [
        config.sops.templates."g-storage-iscsi.env".path
        "-/etc/mirror-monitor/g-storage.env"
      ];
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
}
