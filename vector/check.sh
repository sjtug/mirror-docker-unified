#!/usr/bin/env bash
set -euo pipefail

root_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [ -n "${CONTAINER_RUNTIME:-}" ]; then
  runtime="$CONTAINER_RUNTIME"
elif command -v podman >/dev/null 2>&1; then
  runtime="podman"
else
  runtime="docker"
fi
image="${VECTOR_IMAGE:-docker.io/timberio/vector:0.55.0-alpine}"

command -v "$runtime" >/dev/null 2>&1 || {
  echo "container runtime not found: $runtime" >&2
  exit 1
}

tmp_dir=$(mktemp -d)
cleanup() { rm -rf "$tmp_dir"; }
trap cleanup EXIT

if command -v nix >/dev/null 2>&1; then
  repos_csv="$(nix build --option warn-dirty false --no-link --print-out-paths "$root_dir#repositories-siyuan")"
else
  repos_csv="$tmp_dir/repositories.csv"
  printf 'repo\narchlinux\n/git/linux.git\n' >"$repos_csv"
fi

vector_run() {
  "$runtime" run --rm \
    -e VECTOR_ORG=sjtug \
    -e VECTOR_SERVER=test-edge \
    -v "$root_dir/vector/vector.yaml:/etc/vector/vector.yaml:ro" \
    -v "$root_dir/vector/central-sink.yaml:/etc/vector/central-sink.yaml:ro" \
    -v "$root_dir/vector/run.sh:/etc/vector/run.sh:ro" \
    -v "$root_dir/vector/vector-tests.yaml:/etc/vector/tests.yaml:ro" \
    -v "$repos_csv:/etc/vector/repositories.csv:ro" \
    "$image" "$@"
}

vector_run validate --no-environment \
  /etc/vector/vector.yaml /etc/vector/central-sink.yaml
vector_run test /etc/vector/vector.yaml /etc/vector/tests.yaml
shellcheck "$root_dir/vector/run.sh"

# Missing optional central-forwarding credentials must not take down the local
# Prometheus exporter. A five-second timeout means Vector stayed running.
startup_log="$tmp_dir/startup.log"
set +e
timeout 5 "$runtime" run --rm \
  -e VECTOR_ORG=sjtug \
  -e VECTOR_SERVER=test-edge \
  -v "$root_dir/vector/vector.yaml:/etc/vector/vector.yaml:ro" \
  -v "$root_dir/vector/run.sh:/etc/vector/run.sh:ro" \
  -v "$repos_csv:/etc/vector/repositories.csv:ro" \
  --entrypoint /etc/vector/run.sh \
  "$image" >"$startup_log" 2>&1
startup_status=$?
set -e
if [ "$startup_status" -ne 124 ]; then
  cat "$startup_log" >&2
  echo "Vector did not remain active without central-forwarding TLS files" >&2
  exit 1
fi
grep -Fq 'central forwarding disabled' "$startup_log"
grep -Fq 'Vector has started' "$startup_log"
