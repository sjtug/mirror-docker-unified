# Host-local iSCSI initiator, dm-multipath, and ext4 health textfile collector
# for `mirror-siyuan`.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.mirror;
  siyuanIscsiCollector = pkgs.writeShellScript "mirror-siyuan-iscsi-metrics" ''
    export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${
      lib.makeBinPath [
        pkgs.coreutils
        pkgs.gnugrep
        pkgs.gawk
        pkgs.util-linux
      ]
    }"
    exec ${pkgs.bash}/bin/bash ${./mirror-siyuan-iscsi-metrics} "$@"
  '';
in
{
  sops.secrets."mirror/iscsi.env" = {
    sopsFile = ./secrets/iscsi.sops.env;
    format = "dotenv";
    key = "";
    mode = "0400";
  };

  systemd.services.mirror-siyuan-iscsi-textfile = {
    description = "${cfg.hostLabel} iSCSI/multipath/ext4 textfile metrics";
    shipLogs = true;
    restartIfChanged = false;
    after = [
      "network.target"
      "iscsi.service"
      "multipathd.service"
    ]
    ++ config.runtimeFiles.readyUnits;
    wants = config.runtimeFiles.readyUnits;
    environment = {
      MIRROR_ISCSI_HOST_LABEL = cfg.hostLabel;
      MIRROR_SIYUAN_TEXTFILE_DIR = cfg.collectors.textfileDir;
      MIRROR_ISCSI_MOUNTPOINT = cfg.storage.mountpoint;
    };
    serviceConfig = {
      Type = "oneshot";
      EnvironmentFile = config.sops.secrets."mirror/iscsi.env".path;
      ExecStart = "${siyuanIscsiCollector}";
    };
  };

  systemd.timers.mirror-siyuan-iscsi-textfile = {
    description = "Collect ${cfg.hostLabel} ${cfg.storage.mountpoint} mount and iSCSI metrics every minute";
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
