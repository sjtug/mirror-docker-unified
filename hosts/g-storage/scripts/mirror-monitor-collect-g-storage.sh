#!/usr/bin/env bash
set -euo pipefail

OUT_DIR=${MIRROR_MONITOR_TEXTFILE_DIR:-/var/lib/mirror-monitor/textfile_collector}
OUT_FILE="$OUT_DIR/mirror_storage_tgt.prom"
TARGET_IQN=${MIRROR_STORAGE_TARGET_IQN:?MIRROR_STORAGE_TARGET_IQN must be set}
BACKING_STORE=${MIRROR_STORAGE_BACKING_STORE:?MIRROR_STORAGE_BACKING_STORE must be set}
TARGET_LUN=${MIRROR_STORAGE_LUN:-}

install -d -m 0755 "$OUT_DIR"
TMP_FILE=$(mktemp "$OUT_DIR/.mirror_storage_tgt.prom.XXXXXX")
cleanup() { rm -f "$TMP_FILE"; }
trap cleanup EXIT

now=$(date +%s)
collector_success=1
backend_lio=0
backend_iblock=0
service_active=0
target_ready=0
lun_id="0"
lun_online=0
lun_readonly=-1
backing_store_matches=0
active_nexus=0
active_connections=0
backing_block_readonly=-1
backing_block_size_bytes=0
backing_fs_ext4=0

backing_resolved=$(readlink -f "$BACKING_STORE" 2>/dev/null || echo "$BACKING_STORE")
block_name=$(basename "$backing_resolved")
if [ -r "/sys/class/block/$block_name/ro" ]; then
  backing_block_readonly=$(cat "/sys/class/block/$block_name/ro" 2>/dev/null || echo -1)
fi
if command -v blockdev >/dev/null 2>&1 && [ -b "$backing_resolved" ]; then
  backing_block_size_bytes=$(blockdev --getsize64 "$backing_resolved" 2>/dev/null || echo 0)
fi
if [ "$(lsblk -no FSTYPE "$backing_resolved" 2>/dev/null | head -1)" = "ext4" ]; then
  backing_fs_ext4=1
fi

LIO_TARGET_DIR="/sys/kernel/config/target/iscsi/$TARGET_IQN"
LIO_TPG_DIR="$LIO_TARGET_DIR/tpgt_1"

use_lio=0
if [ -d "$LIO_TARGET_DIR" ] \
  || systemctl is-active --quiet rtslib-fb-targetctl.service 2>/dev/null \
  || systemctl is-active --quiet target.service 2>/dev/null \
  || systemctl is-enabled --quiet rtslib-fb-targetctl.service 2>/dev/null \
  || systemctl is-enabled --quiet target.service 2>/dev/null; then
  use_lio=1
fi

if [ "$use_lio" = 1 ]; then
  backend_lio=1
  if systemctl is-active --quiet rtslib-fb-targetctl.service 2>/dev/null \
    || systemctl is-active --quiet target.service 2>/dev/null; then
    service_active=1
  fi

  if [ -r "$LIO_TPG_DIR/enable" ] && [ "$(cat "$LIO_TPG_DIR/enable" 2>/dev/null || true)" = "1" ]; then
    target_ready=1
  fi

  lun_dir=""
  if [ -n "$TARGET_LUN" ] && [ -d "$LIO_TPG_DIR/lun/lun_${TARGET_LUN}" ]; then
    lun_dir="$LIO_TPG_DIR/lun/lun_${TARGET_LUN}"
    lun_id="$TARGET_LUN"
  elif [ -d "$LIO_TPG_DIR/lun/lun_0" ]; then
    lun_dir="$LIO_TPG_DIR/lun/lun_0"
    lun_id="0"
  else
    for candidate in "$LIO_TPG_DIR"/lun/lun_*; do
      [ -d "$candidate" ] || continue
      lun_dir="$candidate"
      lun_id="${candidate##*/lun_}"
      break
    done
  fi

  if [ -n "$lun_dir" ]; then
    so_dir=""
    for entry in "$lun_dir"/*; do
      if [ -L "$entry" ] && [ -r "$entry/enable" ]; then
        so_dir=$(readlink -f "$entry" 2>/dev/null || true)
        break
      fi
    done

    if [ -n "$so_dir" ]; then
      case "$so_dir" in
        */core/iblock_*/*) backend_iblock=1 ;;
      esac
      if [ "$(cat "$so_dir/enable" 2>/dev/null || true)" = "1" ]; then
        lun_online=1
      fi
      if [ -r "$so_dir/udev_path" ]; then
        udev_path=$(tr -d '\r\n' <"$so_dir/udev_path" 2>/dev/null || true)
        if [ -n "$udev_path" ]; then
          udev_resolved=$(readlink -f "$udev_path" 2>/dev/null || echo "$udev_path")
          [ "$udev_resolved" = "$backing_resolved" ] && backing_store_matches=1
        fi
      fi
    fi

    acl_wp_seen=0
    acl_wp_ro=0
    for mapped_lun in "$LIO_TPG_DIR"/acls/*/lun_*; do
      [ -d "$mapped_lun" ] || continue
      [ -r "$mapped_lun/write_protect" ] || continue
      # Match mapped LUNs pointing to this TPG LUN (or matching lun_id).
      mapped_matches=0
      for link in "$mapped_lun"/*; do
        if [ -L "$link" ] && [ "$(readlink -f "$link" 2>/dev/null || true)" = "$(readlink -f "$lun_dir" 2>/dev/null || true)" ]; then
          mapped_matches=1
          break
        fi
      done
      if [ "$mapped_matches" = 1 ]; then
        acl_wp_seen=1
        if [ "$(cat "$mapped_lun/write_protect" 2>/dev/null || echo 1)" != "0" ]; then
          acl_wp_ro=1
        fi
      fi
    done

    if [ "$backing_block_readonly" = 1 ] || [ "$acl_wp_ro" = 1 ]; then
      lun_readonly=1
    elif [ "$lun_online" = 1 ] && [ "$backing_block_readonly" = 0 ]; then
      if [ "$acl_wp_seen" = 1 ]; then
        lun_readonly=0
      elif [ "$(cat "$LIO_TPG_DIR/attrib/generate_node_acls" 2>/dev/null || echo 0)" = "1" ]; then
        if [ "$(cat "$LIO_TPG_DIR/attrib/demo_mode_write_protect" 2>/dev/null || echo 1)" = "0" ]; then
          lun_readonly=0
        else
          lun_readonly=1
        fi
      fi
    fi
  fi

  for info_file in "$LIO_TPG_DIR"/acls/*/info; do
    [ -r "$info_file" ] || continue
    if grep -q 'TARG_SESS_STATE_LOGGED_IN' "$info_file" 2>/dev/null; then
      active_nexus=$((active_nexus + 1))
    fi
    conn_cnt=$(grep -c 'TARG_CONN_STATE_LOGGED_IN' "$info_file" 2>/dev/null || true)
    active_connections=$((active_connections + conn_cnt))
  done
else
  # Legacy tgtd fallback (kept for transition / rollback compatibility).
  lun_id="${TARGET_LUN:-1}"
  systemctl is-active --quiet tgt.service && service_active=1
  show=
  if ! show=$(tgtadm --mode target --op show 2>/dev/null); then
    collector_success=0
  fi
  if printf '%s\n' "$show" | grep -q "Target [0-9].*: $TARGET_IQN"; then
    target_block=$(printf '%s\n' "$show" | awk -v iqn="$TARGET_IQN" '
      $0 ~ "Target [0-9]+: " iqn {in_target=1; print; next}
      in_target && /^Target [0-9]+:/ {exit}
      in_target {print}
    ')
    printf '%s\n' "$target_block" | grep -q 'State: ready' && target_ready=1
    active_nexus=$(printf '%s\n' "$target_block" | grep -cE '^        I_T nexus: [0-9]+' || true)
    active_connections=$(printf '%s\n' "$target_block" | grep -cE '^            Connection: [0-9]+' || true)
    lun_block=$(printf '%s\n' "$target_block" | awk -v lun="$lun_id" '
      $0 ~ ("LUN: " lun "$") {in_lun=1; print; next}
      in_lun && /LUN: [0-9]+/ {exit}
      in_lun && /^    Account information:/ {exit}
      in_lun {print}
    ')
    printf '%s\n' "$lun_block" | grep -q 'Online: Yes' && lun_online=1
    if printf '%s\n' "$lun_block" | grep -q 'Readonly: Yes'; then
      lun_readonly=1
    elif printf '%s\n' "$lun_block" | grep -q 'Readonly: No'; then
      lun_readonly=0
    fi
    if printf '%s\n' "$lun_block" | grep -q "Backing store path: $BACKING_STORE" \
      || printf '%s\n' "$lun_block" | grep -q "Backing store path: $backing_resolved"; then
      backing_store_matches=1
    fi
  fi
fi

cat >"$TMP_FILE" <<METRICS
# HELP mirror_storage_tgt_collector_success Whether the g-storage iSCSI target collector completed successfully.
# TYPE mirror_storage_tgt_collector_success gauge
mirror_storage_tgt_collector_success{host="g-storage"} $collector_success
# HELP mirror_storage_tgt_collector_timestamp_seconds Unix timestamp of the last g-storage iSCSI target collector run.
# TYPE mirror_storage_tgt_collector_timestamp_seconds gauge
mirror_storage_tgt_collector_timestamp_seconds{host="g-storage"} $now
# HELP mirror_storage_iscsi_backend_lio Whether g-storage is serving the target via kernel LIO (1) rather than legacy tgtd (0).
# TYPE mirror_storage_iscsi_backend_lio gauge
mirror_storage_iscsi_backend_lio{host="g-storage",target_iqn="$TARGET_IQN"} $backend_lio
# HELP mirror_storage_iscsi_iblock Whether the LIO LUN uses the kernel iblock backstore.
# TYPE mirror_storage_iscsi_iblock gauge
mirror_storage_iscsi_iblock{host="g-storage",target_iqn="$TARGET_IQN"} $backend_iblock
# HELP mirror_storage_tgt_service_active Whether the iSCSI target service (rtslib-fb-targetctl/target or legacy tgt) is active on g-storage.
# TYPE mirror_storage_tgt_service_active gauge
mirror_storage_tgt_service_active{host="g-storage"} $service_active
# HELP mirror_storage_tgt_target_ready Whether the expected iSCSI target TPG is enabled and ready.
# TYPE mirror_storage_tgt_target_ready gauge
mirror_storage_tgt_target_ready{host="g-storage",target_iqn="$TARGET_IQN"} $target_ready
# HELP mirror_storage_tgt_lun_online Whether the expected iSCSI LUN is online/enabled.
# TYPE mirror_storage_tgt_lun_online gauge
mirror_storage_tgt_lun_online{host="g-storage",target_iqn="$TARGET_IQN",lun="$lun_id"} $lun_online
# HELP mirror_storage_tgt_lun_readonly Whether the expected iSCSI LUN is read-only; 0 is writable, 1 is read-only, -1 is unknown.
# TYPE mirror_storage_tgt_lun_readonly gauge
mirror_storage_tgt_lun_readonly{host="g-storage",target_iqn="$TARGET_IQN",lun="$lun_id"} $lun_readonly
# HELP mirror_storage_tgt_backing_store_matches Whether the LUN backing store resolves to the expected block device.
# TYPE mirror_storage_tgt_backing_store_matches gauge
mirror_storage_tgt_backing_store_matches{host="g-storage",target_iqn="$TARGET_IQN",backing_store="$BACKING_STORE"} $backing_store_matches
# HELP mirror_storage_tgt_active_nexus Number of active iSCSI sessions (I_T nexuses) for the expected target.
# TYPE mirror_storage_tgt_active_nexus gauge
mirror_storage_tgt_active_nexus{host="g-storage",target_iqn="$TARGET_IQN"} $active_nexus
# HELP mirror_storage_tgt_active_connections Number of active logged-in iSCSI connections for the expected target.
# TYPE mirror_storage_tgt_active_connections gauge
mirror_storage_tgt_active_connections{host="g-storage",target_iqn="$TARGET_IQN"} $active_connections
# HELP mirror_storage_backing_block_readonly Kernel read-only flag for the backing block device; 0 is writable, 1 is read-only, -1 is unknown.
# TYPE mirror_storage_backing_block_readonly gauge
mirror_storage_backing_block_readonly{host="g-storage",device="$BACKING_STORE"} $backing_block_readonly
# HELP mirror_storage_backing_block_size_bytes Backing block device size in bytes.
# TYPE mirror_storage_backing_block_size_bytes gauge
mirror_storage_backing_block_size_bytes{host="g-storage",device="$BACKING_STORE"} $backing_block_size_bytes
# HELP mirror_storage_backing_fs_type_ext4 Whether the backing block device has ext4 filesystem metadata.
# TYPE mirror_storage_backing_fs_type_ext4 gauge
mirror_storage_backing_fs_type_ext4{host="g-storage",device="$BACKING_STORE"} $backing_fs_ext4
METRICS
chmod 0644 "$TMP_FILE"
mv "$TMP_FILE" "$OUT_FILE"
trap - EXIT
