# Managed compressed in-memory swap (zram) safety valve.
#
# Creates a single `/dev/zram0` swap device backed strictly by compressed RAM
# (zero local-disk or iSCSI I/O) and tunes `vm.swappiness` and `vm.page-cluster`
# so cold anonymous pages from uncapped host/sync processes can be compressed
# without disturbing core containers that explicitly set `MemorySwapMax=0`.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.zramSwap;

  startScript = pkgs.writeShellScript "zram-swap-start" ''
    set -euo pipefail

    ${pkgs.procps}/bin/sysctl -q -w vm.swappiness=${toString cfg.swappiness}
    ${pkgs.procps}/bin/sysctl -q -w vm.page-cluster=${toString cfg.pageCluster}

    if ${pkgs.gnugrep}/bin/grep -q '^/dev/zram0 ' /proc/swaps; then
      exit 0
    fi

    if [ ! -e /dev/zram0 ]; then
      ${pkgs.kmod}/bin/modprobe zram num_devices=1
    fi

    # Reset any previously initialized, inactive zram0 before configuring.
    if [ -e /sys/block/zram0/disksize ] && [ "$(cat /sys/block/zram0/disksize)" != "0" ]; then
      ${pkgs.util-linux}/bin/zramctl --reset /dev/zram0
    fi

    ${pkgs.util-linux}/bin/zramctl /dev/zram0 \
      --algorithm ${lib.escapeShellArg cfg.algorithm} \
      --size ${lib.escapeShellArg cfg.size}
    ${pkgs.util-linux}/bin/mkswap -L zram0 /dev/zram0
    ${pkgs.util-linux}/bin/swapon --priority ${toString cfg.priority} /dev/zram0
  '';

  stopScript = pkgs.writeShellScript "zram-swap-stop" ''
    set -euo pipefail

    if ${pkgs.gnugrep}/bin/grep -q '^/dev/zram0 ' /proc/swaps; then
      ${pkgs.util-linux}/bin/swapoff /dev/zram0
    fi

    if [ -e /sys/block/zram0 ]; then
      ${pkgs.util-linux}/bin/zramctl --reset /dev/zram0 || true
    fi
  '';
in
{
  options.services.zramSwap = {
    enable = lib.mkEnableOption "zram compressed in-memory swap safety valve";

    size = lib.mkOption {
      type = lib.types.str;
      default = "8G";
      description = "Uncompressed size of `/dev/zram0` (e.g. `8G`, ~2–3 GiB RAM at 3:1 compression).";
    };

    algorithm = lib.mkOption {
      type = lib.types.str;
      default = "zstd";
      description = "Compression algorithm passed to `zramctl --algorithm` (e.g. `zstd`, `lz4`).";
    };

    priority = lib.mkOption {
      type = lib.types.int;
      default = 100;
      description = "Swap priority passed to `swapon --priority`.";
    };

    swappiness = lib.mkOption {
      type = lib.types.int;
      default = 10;
      description = "`vm.swappiness` persisted in `/etc/sysctl.d/99-zzz-zram-swap.conf` and applied at start.";
    };

    pageCluster = lib.mkOption {
      type = lib.types.int;
      default = 0;
      description = "`vm.page-cluster` (0 disables swap readahead, recommended for zero-seek zram).";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.etc."sysctl.d/99-zzz-zram-swap.conf" = {
      replaceExisting = true;
      text = ''
        # Managed by system-manager (services.zramSwap).
        # Overrides /etc/sysctl.d/99-sysctl.conf (../sysctl.conf).
        vm.swappiness = ${toString cfg.swappiness}
        vm.page-cluster = ${toString cfg.pageCluster}
      '';
    };

    systemd.services.zram-swap = {
      description = "Configure compressed in-memory zram swap (/dev/zram0)";
      wantedBy = [
        "system-manager.target"
        "swap.target"
      ];
      before = [ "swap.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${startScript}";
        ExecStop = "${stopScript}";
      };
    };
  };
}
