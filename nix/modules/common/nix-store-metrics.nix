# Periodic /nix/store directory size & entry-count textfile collector for
# node_exporter, enabled on all system-manager managed hosts.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.nixStoreMetrics;

  defaultHostLabel =
    if config.mirror.enable or false then
      "mirror-${config.mirror.site}"
    else if config.monitor.gStorage.enable or false then
      "g-storage"
    else
      "unknown";

  defaultTextfileDir =
    if config.mirror.enable or false then
      config.mirror.collectors.textfileDir
    else if config.monitor.gStorage.enable or false then
      config.monitor.gStorage.textfileCollectorDir
    else
      "/var/lib/node_exporter/textfile_collector";

  collectorScript = pkgs.writeShellApplication {
    name = "nix-store-size-collector";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.diskus
      pkgs.findutils
      pkgs.gawk
      pkgs.gnugrep
      pkgs.util-linux
    ];
    text = ''
      set -euo pipefail

      host_label="''${NIX_STORE_HOST_LABEL:?NIX_STORE_HOST_LABEL must be set}"
      out_dir="''${NIX_STORE_TEXTFILE_DIR:-/var/lib/node_exporter/textfile_collector}"
      store_dir="''${NIX_STORE_DIR:-/nix/store}"
      threads="''${NIX_STORE_THREADS:-2}"
      lock_file="''${NIX_STORE_LOCK_FILE:-/run/lock/nix-store-size-collector.lock}"
      out_file="$out_dir/nix_store_size.prom"

      mkdir -p "$out_dir" "$(dirname "$lock_file")"
      exec 9>"$lock_file"
      if ! flock -n 9; then
        echo "nix-store-size-collector: lock $lock_file busy; skipping run" >&2
        exit 0
      fi

      escape_label() {
        local val="$1"
        val="''${val//\\/\\\\}"
        val="''${val//\"/\\\"}"
        printf '%s' "$val"
      }

      esc_host="$(escape_label "$host_label")"

      extract_prev_metric() {
        local metric="$1"
        if [ -r "$out_file" ]; then
          grep -E "^''${metric}\{" "$out_file" | head -n 1 | awk '{print $NF}' || true
        fi
      }

      write_metrics() {
        local success="$1"
        local duration="$2"
        local size_bytes="$3"
        local entries="$4"
        local scan_ts="$5"

        local tmp_file
        tmp_file=$(mktemp "$out_dir/.nix_store_size.prom.XXXXXX")
        trap 'rm -f "$tmp_file"' EXIT

        {
          if [ -n "$size_bytes" ]; then
            cat <<EOF
      # HELP nix_store_size_bytes Allocated disk usage of /nix/store in bytes (hardlink-deduplicated).
      # TYPE nix_store_size_bytes gauge
      nix_store_size_bytes{host="$esc_host"} $size_bytes
      EOF
          fi
          if [ -n "$entries" ]; then
            cat <<EOF
      # HELP nix_store_entries Number of top-level entries in /nix/store (excluding .links and lock files).
      # TYPE nix_store_entries gauge
      nix_store_entries{host="$esc_host"} $entries
      EOF
          fi
          if [ -n "$scan_ts" ]; then
            cat <<EOF
      # HELP nix_store_size_scan_timestamp_seconds Unix timestamp of the last successful /nix/store size scan.
      # TYPE nix_store_size_scan_timestamp_seconds gauge
      nix_store_size_scan_timestamp_seconds{host="$esc_host"} $scan_ts
      EOF
          fi
          cat <<EOF
      # HELP nix_store_size_scan_duration_seconds Duration of the last /nix/store size scan in seconds.
      # TYPE nix_store_size_scan_duration_seconds gauge
      nix_store_size_scan_duration_seconds{host="$esc_host"} $duration
      # HELP nix_store_size_collector_success Whether the last /nix/store size scan completed successfully.
      # TYPE nix_store_size_collector_success gauge
      nix_store_size_collector_success{host="$esc_host"} $success
      EOF
        } >"$tmp_file"

        chmod 0644 "$tmp_file"
        mv "$tmp_file" "$out_file"
        trap - EXIT
      }

      format_duration() {
        local start_ns="$1"
        local end_ns="$2"
        local diff_ns=$((end_ns - start_ns))
        if [ "$diff_ns" -lt 0 ]; then
          diff_ns=0
        fi
        local sec=$((diff_ns / 1000000000))
        local ms=$(((diff_ns % 1000000000) / 1000000))
        printf '%d.%03d' "$sec" "$ms"
      }

      start_ns=$(date +%s%N)
      size_bytes=""
      entries=""
      ok=0

      # Retry once to tolerate store paths vanishing mid-scan during GC/builds.
      for attempt in 1 2; do
        if [ -d "$store_dir" ] \
          && raw_size=$(diskus --threads "$threads" -- "$store_dir" 2>/dev/null) \
          && [[ "$raw_size" =~ ^[0-9]+$ ]] \
          && raw_entries=$(find "$store_dir" -mindepth 1 -maxdepth 1 ! -name '.links' ! -name '*.lock' -printf '.\n' 2>/dev/null | wc -l) \
          && [[ "$raw_entries" =~ ^[0-9]+$ ]]; then
          size_bytes="$raw_size"
          entries="$raw_entries"
          ok=1
          break
        fi
        if [ "$attempt" -eq 1 ]; then
          sleep 2
        fi
      done

      end_ns=$(date +%s%N)
      duration=$(format_duration "$start_ns" "$end_ns")

      if [ "$ok" -eq 1 ]; then
        scan_ts=$(date +%s)
        write_metrics 1 "$duration" "$size_bytes" "$entries" "$scan_ts"
      else
        prev_size=$(extract_prev_metric "nix_store_size_bytes")
        prev_entries=$(extract_prev_metric "nix_store_entries")
        prev_ts=$(extract_prev_metric "nix_store_size_scan_timestamp_seconds")
        write_metrics 0 "$duration" "$prev_size" "$prev_entries" "$prev_ts"
        echo "nix-store-size-collector: failed to scan $store_dir" >&2
        exit 1
      fi
    '';
  };
in
{
  options.services.nixStoreMetrics = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Enable periodic /nix/store directory size observation via node_exporter textfile collector.";
    };

    hostLabel = lib.mkOption {
      type = lib.types.str;
      default = defaultHostLabel;
      defaultText = lib.literalExpression ''
        "mirror-<site>" on mirror hosts, "g-storage" on monitor host
      '';
      description = "Prometheus `host` label emitted on nix_store_* metrics.";
    };

    textfileDir = lib.mkOption {
      type = lib.types.str;
      default = defaultTextfileDir;
      defaultText = lib.literalExpression ''
        config.mirror.collectors.textfileDir on mirror hosts, config.monitor.gStorage.textfileCollectorDir on g-storage
      '';
      description = "Host directory where node_exporter reads textfile collector .prom files.";
    };

    storeDir = lib.mkOption {
      type = lib.types.str;
      default = "/nix/store";
      description = "Nix store directory measured by the collector.";
    };

    interval = lib.mkOption {
      type = lib.types.str;
      default = "30min";
      description = "Systemd timer OnUnitActiveSec interval between /nix/store size scans.";
    };

    threads = lib.mkOption {
      type = lib.types.ints.positive;
      default = 2;
      description = "Worker thread count passed to diskus.";
    };

    collectorScript = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      default = collectorScript;
      description = "Packaged nix-store-size-collector script derivation.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.hostLabel != "" && cfg.hostLabel != "unknown";
        message = "services.nixStoreMetrics.hostLabel must be configured (got ${cfg.hostLabel}).";
      }
    ];

    systemd.tmpfiles.rules = [
      "d ${cfg.textfileDir} 0755 root root -"
    ];

    systemd.services.nix-store-size-textfile = {
      description = "Collect ${cfg.storeDir} size metrics for node_exporter (${cfg.hostLabel})";
      shipLogs = true;
      restartIfChanged = false;
      environment = {
        NIX_STORE_HOST_LABEL = cfg.hostLabel;
        NIX_STORE_TEXTFILE_DIR = cfg.textfileDir;
        NIX_STORE_DIR = cfg.storeDir;
        NIX_STORE_THREADS = toString cfg.threads;
        NIX_STORE_LOCK_FILE = "/run/lock/nix-store-size-collector.lock";
      };
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lib.getExe collectorScript;
        TimeoutStartSec = "15min";
        Nice = 19;
        CPUSchedulingPolicy = "idle";
        IOSchedulingClass = "idle";
        MemoryMax = "256M";
        UMask = "0022";
        NoNewPrivileges = true;
        PrivateTmp = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        ReadOnlyPaths = [ cfg.storeDir ];
        ReadWritePaths = [
          cfg.textfileDir
          "/run/lock"
        ];
      };
    };

    systemd.timers.nix-store-size-textfile = {
      description = "Periodically collect ${cfg.storeDir} size metrics (${cfg.hostLabel})";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "2min";
        OnActiveSec = "2min";
        OnUnitActiveSec = cfg.interval;
        RandomizedDelaySec = "2min";
        AccuracySec = "30s";
        Persistent = true;
      };
    };
  };
}
