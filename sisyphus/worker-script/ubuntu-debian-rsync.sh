#!/bin/bash

# Two-stage rsync for Debian/Ubuntu apt repositories:
#   Stage 1: transfer pool packages directly into place (no --delay-updates, no
#            --delete) while excluding index/metadata files so interrupted
#            multi-GB syncs resume cleanly without staging bloat.
#   Stage 2: update metadata indexes and remove obsolete files with
#            --delete --delete-after.
#
# Optional tunables under `[repos.<name>.sync.env]` in config.toml (exported as LUG_*):
#   rsync_filter_file  path to an rsync merge filter file (e.g. /worker-script/debian-archive.filter)
#   rsync_extra_flags  extra rsync flags appended to both stages
#   ignore_vanish      treat exit code 24 (vanished source files) as success
#   use_proxy          route rsync via mihomo:8080 when truthy
#   rsync_retries      extra attempts per stage after the first one (default 4)
#   rsync_retry_base   initial backoff in seconds, doubled per attempt (default 30)
#   rsync_retry_cap    maximum backoff in seconds (default 600)

set -u

fatal() {
  echo "$1" >&2
  exit 1
}

warn() {
  echo "$1" >&2
}

if [ -n "${LUG_mirror_path:-}" ]; then
  LUG_path="$LUG_mirror_path"
fi

RSYNCSOURCE="$LUG_source"
BASEDIR="$LUG_path"

if [ ! -d "$BASEDIR" ]; then
  warn "${BASEDIR} does not exist yet, trying to create it..."
  mkdir -p "$BASEDIR" || fatal "Creation of ${BASEDIR} failed."
fi

if [ -n "${LUG_use_proxy:-}" ] && [ "${LUG_use_proxy}" != "false" ] && [ "${LUG_use_proxy}" != "0" ]; then
  export RSYNC_PROXY=mihomo:8080
fi

max_retries="${LUG_rsync_retries:-4}"
retry_base="${LUG_rsync_retry_base:-30}"
retry_cap="${LUG_rsync_retry_cap:-600}"

# Transient failures worth retrying (matches rsync.sh).
is_retryable() {
  case "$1" in
    5 | 10 | 12 | 23 | 30 | 35) return 0 ;;
    *) return 1 ;;
  esac
}

common_args=(
  --recursive --times --links --safe-links --hard-links
  --no-o --no-g --stats --timeout=600
  --partial-dir=.rsync-partial
  --exclude=".~tmp~"
)

if [[ "$RSYNCSOURCE" == rsync://* || "$RSYNCSOURCE" == *::* ]]; then
  common_args+=(--contimeout=60)
fi

if [ -n "${LUG_rsync_filter_file:-}" ]; then
  if [ ! -r "$LUG_rsync_filter_file" ]; then
    fatal "Filter file not readable: ${LUG_rsync_filter_file}"
  fi
  common_args+=(--filter="merge ${LUG_rsync_filter_file}")
fi

run_stage() {
  local stage_name="$1"
  shift
  local stage_args=("$@")
  local tmp_stderr
  tmp_stderr=$(mktemp "/tmp/lug-debian-rsync.XXX")

  local attempt=0
  local retcode=0
  while :; do
    attempt=$((attempt + 1))

    if [ -n "${LUG_rsync_extra_flags:-}" ]; then
      # shellcheck disable=SC2086
      eval rsync '"${common_args[@]}"' '"${stage_args[@]}"' "$LUG_rsync_extra_flags" '"$RSYNCSOURCE"' '"$BASEDIR"' 2> "$tmp_stderr"
    else
      rsync "${common_args[@]}" "${stage_args[@]}" "$RSYNCSOURCE" "$BASEDIR" 2> "$tmp_stderr"
    fi
    retcode="$?"

    if [ -n "${LUG_ignore_vanish:-}" ] && [ "$retcode" -eq 24 ]; then
      if grep -E '^(file has vanished: |rsync warning: some files vanished before they could be transferred)' "$tmp_stderr"; then
        retcode=0
      fi
    fi

    if [ "$retcode" -eq 0 ]; then
      break
    fi

    if [ "$attempt" -gt "$max_retries" ] || ! is_retryable "$retcode"; then
      break
    fi

    local delay=$((retry_base << (attempt - 1)))
    if [ "$delay" -gt "$retry_cap" ]; then
      delay=$retry_cap
    fi
    delay=$((delay + RANDOM % (retry_base + 1)))
    echo "[${LUG_name:-debian-rsync}] ${stage_name} attempt ${attempt} failed (exit ${retcode}), retrying in ${delay}s" >&2
    cat "$tmp_stderr" >&2
    sleep "$delay"
  done

  cat "$tmp_stderr" >&2
  rm -f "$tmp_stderr"
  return "$retcode"
}

# Stage 1: download pool packages directly into place before updating metadata indexes.
run_stage "stage1" \
  --exclude="Packages*" \
  --exclude="Sources*" \
  --exclude="Release*" \
  --exclude="InRelease" \
  --exclude="Contents-*" \
  --exclude="Translation-*" \
  --exclude="by-hash/" \
  --exclude="project/trace/*" \
  || fatal "First stage of sync failed."

# Stage 2: update metadata indexes and purge obsolete / hidden files.
run_stage "stage2" \
  --delete \
  --delete-after \
  || fatal "Second stage of sync failed."

chmod 755 "$BASEDIR"
