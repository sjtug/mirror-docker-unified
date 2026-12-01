#!/usr/bin/env bash
# Mirror a scoped set of refs from an upstream OSTree archive-z2 repository
# using native `ostree pull --mirror`, preserving upstream `.commitmeta` GPG
# signatures, pruning stale refs/commits, and updating `/summary`.
set -euo pipefail

export LC_ALL=C

UPSTREAM="${LUG_source:?LUG_source is required}"
DEST="${LUG_path:?LUG_path is required}"
DEPTH="${LUG_ostree_depth:-10}"
KEEP_RELEASES="${LUG_ostree_keep_releases:-3}"
ARCHES="${LUG_ostree_arches:-x86_64 aarch64}"
INCLUDE_RAWHIDE="${LUG_ostree_include_rawhide:-true}"
INCLUDE_COREOS="${LUG_ostree_include_coreos:-true}"
CONCURRENCY="${LUG_ostree_concurrency:-8}"
REF_RETRIES="${LUG_ostree_ref_retries:-3}"
REF_TIMEOUT="${LUG_ostree_ref_timeout:-2h}"
DISABLE_FSYNC="${LUG_ostree_disable_fsync:-true}"
COMMIT_METADATA_ONLY="${LUG_ostree_commit_metadata_only:-false}"

if [ -n "${LUG_use_proxy:-}" ] && [ "${LUG_use_proxy}" != "false" ] && [ "${LUG_use_proxy}" != "0" ]; then
  export http_proxy=http://mihomo:8080
  export https_proxy=http://mihomo:8080
  export HTTP_PROXY=http://mihomo:8080
  export HTTPS_PROXY=http://mihomo:8080
fi

is_truthy() {
  case "${1,,}" in
    1 | true | yes | on) return 0 ;;
    *) return 1 ;;
  esac
}

mkdir -p "$DEST"

if [ ! -f "$DEST/config" ]; then
  echo "Initializing archive-z2 OSTree repository at $DEST"
  ostree --repo="$DEST" init --mode=archive-z2
fi

# Guard against filling the mirror disk and ensure the upstream remote stays in sync.
ostree --repo="$DEST" config set core.min-free-space-percent 2
ostree --repo="$DEST" remote add --if-not-exists --no-gpg-verify origin "$UPSTREAM"
ostree --repo="$DEST" config set 'remote "origin".url' "$UPSTREAM"
ostree --repo="$DEST" config set 'remote "origin".gpg-verify' false

fetch_remote_refs() {
  local attempt
  for attempt in 1 2 3; do
    if ostree --repo="$DEST" remote refs origin; then
      return 0
    fi
    echo "WARN: ostree remote refs failed (attempt $attempt/3)" >&2
    sleep $((attempt * 5))
  done
  return 1
}

ALL_REFS_FILE=$(mktemp)
TARGET_REFS_FILE=$(mktemp)
cleanup() {
  rm -f "$ALL_REFS_FILE" "$TARGET_REFS_FILE"
}
trap cleanup EXIT

echo "Fetching upstream ref list from $UPSTREAM ..."
fetch_remote_refs > "$ALL_REFS_FILE"

python3 - "$ALL_REFS_FILE" "$TARGET_REFS_FILE" \
  "$KEEP_RELEASES" "$ARCHES" "$INCLUDE_RAWHIDE" "$INCLUDE_COREOS" <<'PY'
import pathlib
import re
import sys

all_refs_path, target_refs_path, keep_raw, arches_raw, rawhide_raw, coreos_raw = sys.argv[1:7]
keep_releases = int(keep_raw)
arches = set(arches_raw.split())
include_rawhide = rawhide_raw.lower() in ("1", "true", "yes", "on")
include_coreos = coreos_raw.lower() in ("1", "true", "yes", "on")

raw_refs = []
for line in pathlib.Path(all_refs_path).read_text(encoding="utf-8").splitlines():
    line = line.strip()
    if not line:
        continue
    if line.startswith("origin:"):
        line = line[len("origin:"):]
    raw_refs.append(line)

release_re = re.compile(r"^fedora/([0-9]+)/([^/]+)/.+$")
rawhide_re = re.compile(r"^fedora/rawhide/([^/]+)/.+$")
coreos_re = re.compile(r"^fedora/([^/]+)/coreos/.+$")

numeric_releases = sorted(
    {
        int(m.group(1))
        for ref in raw_refs
        if (m := release_re.match(ref)) and m.group(2) in arches
    },
    reverse=True,
)
kept_releases = set(numeric_releases[:keep_releases]) if keep_releases > 0 else set()

selected = []
for ref in raw_refs:
    if (m := release_re.match(ref)) and int(m.group(1)) in kept_releases and m.group(2) in arches:
        selected.append(ref)
    elif include_rawhide and (m := rawhide_re.match(ref)) and m.group(1) in arches:
        selected.append(ref)
    elif include_coreos and (m := coreos_re.match(ref)) and m.group(1) in arches:
        selected.append(ref)

selected = sorted(set(selected))
if not selected:
    sys.stderr.write(
        f"ERROR: 0 refs matched from {len(raw_refs)} upstream refs "
        f"(keep_releases={keep_releases}, arches={sorted(arches)})\n"
    )
    sys.exit(1)

pathlib.Path(target_refs_path).write_text("\n".join(selected) + "\n", encoding="utf-8")
kept_str = ", ".join(str(r) for r in sorted(kept_releases, reverse=True))
print(
    f"Selected {len(selected)} of {len(raw_refs)} upstream refs "
    f"(releases=[{kept_str}], rawhide={include_rawhide}, coreos={include_coreos}, arches={sorted(arches)})"
)
PY

mapfile -t TARGET_REFS < "$TARGET_REFS_FILE"
TOTAL="${#TARGET_REFS[@]}"

PULL_ARGS=(
  --repo="$DEST"
  pull
  --mirror
  --depth="$DEPTH"
  --network-retries=5
  --low-speed-limit-bytes=1000
  --low-speed-time-seconds=60
  --max-outstanding-fetcher-requests="$CONCURRENCY"
)
if is_truthy "$DISABLE_FSYNC"; then
  PULL_ARGS+=(--disable-fsync)
fi
if is_truthy "$COMMIT_METADATA_ONLY"; then
  PULL_ARGS+=(--commit-metadata-only)
fi

FAILED_REFS=()
idx=0
for ref in "${TARGET_REFS[@]}"; do
  idx=$((idx + 1))
  ok=0
  for attempt in $(seq 1 "$REF_RETRIES"); do
    echo "[$idx/$TOTAL] pulling $ref (depth=$DEPTH, attempt $attempt/$REF_RETRIES)"
    if timeout "$REF_TIMEOUT" ostree "${PULL_ARGS[@]}" origin "$ref"; then
      ok=1
      break
    fi
    echo "WARN: pull failed for $ref (attempt $attempt/$REF_RETRIES)" >&2
    if [ "$attempt" -lt "$REF_RETRIES" ]; then
      sleep $((attempt * 10))
    fi
  done
  if [ "$ok" -ne 1 ]; then
    FAILED_REFS+=("$ref")
  fi
done

if [ "${#FAILED_REFS[@]}" -eq 0 ]; then
  # Remove local refs that have aged out (e.g., an older Fedora release rolling off).
  declare -A TARGET_SET=()
  for ref in "${TARGET_REFS[@]}"; do
    TARGET_SET["$ref"]=1
  done

  while IFS= read -r local_ref; do
    [ -z "$local_ref" ] && continue
    # Never delete remote tracking refs if any exist; only manage mirrored head refs.
    if [[ "$local_ref" == *:* ]]; then
      continue
    fi
    if [ -z "${TARGET_SET[$local_ref]+x}" ]; then
      echo "Deleting expired local ref: $local_ref"
      ostree --repo="$DEST" refs --delete "$local_ref"
    fi
  done < <(ostree --repo="$DEST" refs)

  echo "Pruning unreachable objects and commits beyond depth=$DEPTH ..."
  ostree --repo="$DEST" prune --refs-only --depth="$DEPTH"
else
  echo "WARN: ${#FAILED_REFS[@]} of $TOTAL refs failed; skipping ref deletion and prune" >&2
fi

echo "Updating repository summary ..."
ostree --repo="$DEST" summary --update

if [ "${#FAILED_REFS[@]}" -gt 0 ]; then
  printf 'ERROR: failed refs:\n' >&2
  printf '  - %s\n' "${FAILED_REFS[@]}" >&2
  exit 1
fi

echo "OSTree sync complete ($TOTAL refs, depth=$DEPTH)."
