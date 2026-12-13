#!/bin/bash
# Shared rsync execution helper (no eval; strict argv array passing).

# Run rsync once with optional exit-24 vanish suppression.
# Usage: run_rsync_once <source> <dest> <args...>
run_rsync_once() {
  local src="$1"
  local dest="$2"
  shift 2

  local tmp_stderr
  tmp_stderr="$(mktemp "/tmp/sisyphus-rsync.XXXXXX")"
  local retcode=0

  rsync "$@" "$src" "$dest" 2> "$tmp_stderr" || retcode=$?

  if is_truthy "${SISYPHUS_ignore_vanish:-}" && [ "$retcode" -eq 24 ]; then
    if grep -Eq '^(file has vanished: |rsync warning: some files vanished before they could be transferred)' "$tmp_stderr"; then
      retcode=0
    fi
  fi

  cat "$tmp_stderr" >&2
  rm -f "$tmp_stderr"
  return "$retcode"
}
