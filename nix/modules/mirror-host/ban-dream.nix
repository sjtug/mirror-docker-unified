# Periodic BanDream mirror abuse MMDB sync (`ban-dream-mmdb.{service,timer}`).
#
# Reuses each mirror host's `mirrorz-log` mTLS client credentials
# (`mirror.vector.tlsDir`) to download, exhaustively validate, and atomically
# publish `report.mmdb` under `mirror.banDream.dataDir`, mounted read-only into
# Caddy at `/etc/caddy/ban-dream:ro`.
{
  config,
  lib,
  pkgs,
  mirrorPackages,
  ...
}:
let
  cfg = config.mirror;
  bdCfg = cfg.banDream;

  updaterScript = pkgs.writeShellApplication {
    name = "update-ban-dream-mmdb";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
      pkgs.gawk
      pkgs.gnugrep
      pkgs.util-linux
      bdCfg.validatorPackage
    ];
    text = ''
      set -euo pipefail
      umask 022

      # Domestic CERNET endpoint; bypass any inherited HTTP/HTTPS proxy.
      unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY all_proxy ALL_PROXY

      ban_dir="''${BAN_DREAM_DIR:?BAN_DREAM_DIR must be set}"
      ban_tls="''${BAN_DREAM_TLS_DIR:-}"
      ban_ca="''${BAN_DREAM_TLS_CA:-''${ban_tls:+$ban_tls/ca.crt}}"
      ban_cert="''${BAN_DREAM_TLS_CERT:-''${ban_tls:+$ban_tls/client.crt}}"
      ban_key="''${BAN_DREAM_TLS_KEY:-''${ban_tls:+$ban_tls/client.key}}"
      ban_url="''${BAN_DREAM_URL:?BAN_DREAM_URL must be set}"
      host_label="''${BAN_DREAM_HOST_LABEL:-mirror-unknown}"
      textfile_dir="''${BAN_DREAM_TEXTFILE_DIR:-}"

      dest="$ban_dir/report.mmdb"
      out_file=""
      if [[ -n "$textfile_dir" ]]; then
        out_file="$textfile_dir/ban_dream_mmdb.prom"
      fi

      install -d -m 0755 "$ban_dir"
      if [[ -n "$textfile_dir" ]]; then
        install -d -m 0755 "$textfile_dir"
      fi

      exec 9>"$ban_dir/.refresh.lock"
      flock -n 9 || exit 0

      ban_tmp=""
      prom_tmp=""
      cleanup() {
        if [[ -n "$ban_tmp" ]]; then
          rm -f "$ban_tmp"
        fi
        if [[ -n "$prom_tmp" ]]; then
          rm -f "$prom_tmp"
        fi
      }
      trap cleanup EXIT

      escape_label() {
        local val="$1"
        val="''${val//\\/\\\\}"
        val="''${val//\"/\\\"}"
        printf '%s' "$val"
      }

      esc_host="$(escape_label "$host_label")"

      extract_prev_metric() {
        local metric="$1"
        if [[ -n "$out_file" && -r "$out_file" ]]; then
          grep -E "^''${metric}\{" "$out_file" | head -n 1 | awk '{print $NF}' || true
        fi
      }

      write_metrics() {
        local success="$1"
        local sync_ts="$2"
        local build_epoch="$3"
        local records="$4"
        local mtime="$5"
        local size_bytes="$6"

        if [[ -z "$out_file" ]]; then
          return 0
        fi

        prom_tmp=$(mktemp "$textfile_dir/.ban_dream_mmdb.prom.XXXXXXXX")
        {
          cat <<EOF
      # HELP mirror_bandream_sync_success Whether the last BanDream MMDB refresh succeeded (1) or failed (0).
      # TYPE mirror_bandream_sync_success gauge
      mirror_bandream_sync_success{host="$esc_host"} $success
      EOF
          if [[ -n "$sync_ts" ]]; then
            cat <<EOF
      # HELP mirror_bandream_sync_timestamp_seconds Unix timestamp of the last successful BanDream MMDB check.
      # TYPE mirror_bandream_sync_timestamp_seconds gauge
      mirror_bandream_sync_timestamp_seconds{host="$esc_host"} $sync_ts
      EOF
          fi
          if [[ -n "$build_epoch" ]]; then
            cat <<EOF
      # HELP mirror_bandream_db_build_timestamp_seconds Build epoch recorded in the installed BanDream MMDB metadata.
      # TYPE mirror_bandream_db_build_timestamp_seconds gauge
      mirror_bandream_db_build_timestamp_seconds{host="$esc_host"} $build_epoch
      EOF
          fi
          if [[ -n "$records" ]]; then
            cat <<EOF
      # HELP mirror_bandream_db_records Number of distinct reachable records in the installed BanDream MMDB.
      # TYPE mirror_bandream_db_records gauge
      mirror_bandream_db_records{host="$esc_host"} $records
      EOF
          fi
          if [[ -n "$mtime" ]]; then
            cat <<EOF
      # HELP mirror_bandream_db_mtime_seconds Modification timestamp of the installed BanDream MMDB file.
      # TYPE mirror_bandream_db_mtime_seconds gauge
      mirror_bandream_db_mtime_seconds{host="$esc_host"} $mtime
      EOF
          fi
          if [[ -n "$size_bytes" ]]; then
            cat <<EOF
      # HELP mirror_bandream_db_size_bytes Size of the installed BanDream MMDB file in bytes.
      # TYPE mirror_bandream_db_size_bytes gauge
      mirror_bandream_db_size_bytes{host="$esc_host"} $size_bytes
      EOF
          fi
        } >"$prom_tmp"

        chmod 0644 "$prom_tmp"
        mv -f "$prom_tmp" "$out_file"
        prom_tmp=""
      }

      record_failure() {
        local message="$1"
        local prev_sync_ts prev_build_epoch prev_records cur_mtime cur_size
        prev_sync_ts="$(extract_prev_metric "mirror_bandream_sync_timestamp_seconds")"
        prev_build_epoch="$(extract_prev_metric "mirror_bandream_db_build_timestamp_seconds")"
        prev_records="$(extract_prev_metric "mirror_bandream_db_records")"
        cur_mtime=""
        cur_size=""
        if [[ -f "$dest" ]]; then
          cur_mtime="$(stat -c %Y "$dest")"
          cur_size="$(stat -c %s "$dest")"
        fi
        write_metrics 0 "$prev_sync_ts" "$prev_build_epoch" "$prev_records" "$cur_mtime" "$cur_size"
        echo "update-ban-dream-mmdb: $message" >&2
        exit 1
      }

      if [[ -z "$ban_ca" || -z "$ban_cert" || -z "$ban_key" || ! -r "$ban_ca" || ! -r "$ban_cert" || ! -r "$ban_key" ]]; then
        record_failure "mTLS credentials are missing or unreadable (''${ban_tls:-explicit paths})"
      fi

      ban_tmp=$(mktemp "$ban_dir/.report.mmdb.XXXXXXXX")

      if ! curl --fail --silent --show-error --proto '=https' --tlsv1.2 \
        --connect-timeout 10 --max-time 120 --retry 1 --retry-max-time 240 --retry-delay 2 \
        --cert "$ban_cert" --key "$ban_key" --cacert "$ban_ca" \
        --output "$ban_tmp" "$ban_url"; then
        record_failure "failed to download BanDream MMDB"
      fi

      if [[ ! -s "$ban_tmp" ]]; then
        record_failure "BanDream download is empty; keeping installed database"
      fi

      if ! validation_fields="$(validate-ban-dream-mmdb --format fields "$ban_tmp")"; then
        record_failure "BanDream MMDB validation failed; keeping installed database"
      fi

      read -r records build_epoch ip_version <<<"$validation_fields"
      if [[ ! "$records" =~ ^[0-9]+$ || ! "$build_epoch" =~ ^[0-9]+$ ]]; then
        record_failure "unexpected validator output: $validation_fields"
      fi

      ban_new_hash=$(sha256sum "$ban_tmp")
      ban_new_hash=''${ban_new_hash%% *}
      now_ts=$(date +%s)

      if [[ -f "$dest" ]]; then
        ban_old_hash=$(sha256sum "$dest")
        ban_old_hash=''${ban_old_hash%% *}
        if [[ "$ban_new_hash" == "$ban_old_hash" ]]; then
          cur_mtime="$(stat -c %Y "$dest")"
          cur_size="$(stat -c %s "$dest")"
          write_metrics 1 "$now_ts" "$build_epoch" "$records" "$cur_mtime" "$cur_size"
          echo "BanDream MMDB unchanged (records=$records, ip_version=$ip_version, build_epoch=$build_epoch)"
          exit 0
        fi
      fi

      chmod 0644 "$ban_tmp"
      stamp=$now_ts
      if [[ -f "$dest" ]]; then
        old_mtime="$(stat -c %Y "$dest")"
        if (( stamp <= old_mtime )); then
          stamp=$((old_mtime + 1))
        fi
      fi
      touch -d "@$stamp" "$ban_tmp"
      mv -f "$ban_tmp" "$dest"
      ban_tmp=""

      cur_mtime="$(stat -c %Y "$dest")"
      cur_size="$(stat -c %s "$dest")"
      write_metrics 1 "$now_ts" "$build_epoch" "$records" "$cur_mtime" "$cur_size"
      echo "BanDream MMDB replaced: $ban_new_hash (records=$records, ip_version=$ip_version, build_epoch=$build_epoch)"
    '';
  };
in
{
  options.mirror.banDream = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Enable periodic BanDream MMDB download, validation, and Caddy read-only mount.";
    };

    url = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Optional explicit mTLS HTTPS endpoint serving the BanDream MMDB file; when null, `environmentFile` must provide `BAN_DREAM_URL`.";
    };

    environmentFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Optional runtime host path to a dotenv file providing `BAN_DREAM_URL`.";
    };

    dataDir = lib.mkOption {
      type = lib.types.str;
      default = "${cfg.dataDir}/caddy/ban-dream";
      defaultText = lib.literalExpression ''"''${config.mirror.dataDir}/caddy/ban-dream"'';
      description = "Host directory storing the validated BanDream `report.mmdb`.";
    };

    containerDir = lib.mkOption {
      type = lib.types.str;
      default = "/etc/caddy/ban-dream";
      description = "Container mountpoint inside Caddy for BanDream `report.mmdb`.";
    };

    tlsDir = lib.mkOption {
      type = lib.types.str;
      default = cfg.mirrorzTlsDir;
      defaultText = lib.literalExpression "config.mirror.mirrorzTlsDir";
      description = "Host directory holding the mTLS client credentials (`ca.crt`, `client.crt`, `client.key`).";
    };

    interval = lib.mkOption {
      type = lib.types.str;
      default = "5min";
      description = "Systemd timer `OnUnitActiveSec` refresh cadence for BanDream MMDB.";
    };

    validatorPackage = lib.mkOption {
      type = lib.types.package;
      default = mirrorPackages.validate-ban-dream-mmdb;
      defaultText = lib.literalExpression "mirrorPackages.validate-ban-dream-mmdb";
      description = "Packaged BanDream MMDB validator CLI.";
    };

    textfileDir = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = if cfg.collectors.enable then config.services.nodeExporter.textfileDir else null;
      defaultText = lib.literalExpression "if config.mirror.collectors.enable then config.services.nodeExporter.textfileDir else null";
      description = "Optional host node_exporter textfile collector directory for `ban_dream_mmdb.prom`.";
    };

    updaterScript = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      default = updaterScript;
      description = "Packaged `update-ban-dream-mmdb` shell application derivation.";
    };
  };

  config = lib.mkIf (cfg.enable && bdCfg.enable) {
    assertions = [
      {
        assertion = bdCfg.url != null || bdCfg.environmentFile != null;
        message = "Either mirror.banDream.url or mirror.banDream.environmentFile must be set when mirror.banDream.enable is true.";
      }
    ];

    systemd.tmpfiles.rules = [
      "d ${bdCfg.dataDir} 0755 root root -"
    ]
    ++ lib.optional (
      bdCfg.textfileDir != null
      && (
        !config.services.nodeExporter.enable
        || bdCfg.textfileDir != config.services.nodeExporter.textfileDir
      )
    ) "d ${bdCfg.textfileDir} 0755 root root -";

    mirror.caddy.extraVolumes = [
      "${bdCfg.dataDir}:${bdCfg.containerDir}:ro"
    ];

    systemd.services.ban-dream-mmdb = {
      description = "Refresh BanDream mirror abuse database using mTLS";
      shipLogs = true;
      restartIfChanged = false;
      after = [ "network-online.target" ] ++ config.runtimeFiles.readyUnits;
      wants = [ "network-online.target" ] ++ config.runtimeFiles.readyUnits;
      environment = {
        BAN_DREAM_DIR = bdCfg.dataDir;
        BAN_DREAM_HOST_LABEL = cfg.hostLabel;
      }
      // (
        if cfg.mirrorzTls.caFile != null then
          {
            BAN_DREAM_TLS_CA = cfg.mirrorzTls.caFile;
            BAN_DREAM_TLS_CERT = cfg.mirrorzTls.certFile;
            BAN_DREAM_TLS_KEY = cfg.mirrorzTls.keyFile;
          }
        else
          {
            BAN_DREAM_TLS_DIR = bdCfg.tlsDir;
          }
      )
      // lib.optionalAttrs (bdCfg.url != null) {
        BAN_DREAM_URL = bdCfg.url;
      }
      // lib.optionalAttrs (bdCfg.textfileDir != null) {
        BAN_DREAM_TEXTFILE_DIR = bdCfg.textfileDir;
      };
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lib.getExe updaterScript;
        TimeoutStartSec = "6min";
        UMask = "0022";
        NoNewPrivileges = true;
        PrivateTmp = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        ReadWritePaths = [
          bdCfg.dataDir
        ]
        ++ lib.optional (bdCfg.textfileDir != null) bdCfg.textfileDir;
      }
      // lib.optionalAttrs (bdCfg.url == null && bdCfg.environmentFile != null) {
        EnvironmentFile = bdCfg.environmentFile;
      };
    };

    systemd.timers.ban-dream-mmdb = {
      description = "Refresh BanDream mirror abuse database every ${bdCfg.interval}";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "1min";
        OnActiveSec = "1min";
        OnUnitActiveSec = bdCfg.interval;
        AccuracySec = "10s";
        Persistent = true;
      };
    };
  };
}
