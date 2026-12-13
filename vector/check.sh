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

for cmd in "$runtime" shellcheck timeout sops; do
  command -v "$cmd" >/dev/null 2>&1 || {
    echo "required tool not found: $cmd" >&2
    exit 1
  }
done

tmp_dir=$(mktemp -d)
chmod 0700 "$tmp_dir"
cleanup() { rm -rf "$tmp_dir"; }
trap cleanup EXIT

vector_yaml="$tmp_dir/vector.yaml"
central_sink_yaml="$tmp_dir/central-sink.yaml"
sops -d --input-type json --output-type binary "$root_dir/secrets/mirrors/vector.sops.yaml" >"$vector_yaml"
sops -d --input-type json --output-type binary "$root_dir/secrets/mirrors/vector-central-sink.sops.yaml" >"$central_sink_yaml"
chmod 0644 "$vector_yaml" "$central_sink_yaml"

repos_csvs=()
if command -v nix >/dev/null 2>&1; then
  for site in siyuan zhiyuan ftp; do
    repos_csvs+=("$(nix build --option warn-dirty false --no-link --print-out-paths "$root_dir#repositories-${site}")")
  done
else
  repos_csv="$tmp_dir/repositories.csv"
  printf 'repo\narchlinux\n/git/linux.git\n' >"$repos_csv"
  repos_csvs+=("$repos_csv")
fi

repos_csv="${repos_csvs[0]}"

vector_run() {
  local csv="$1"
  shift
  "$runtime" run --rm \
    -e VECTOR_ORG=sjtug \
    -e VECTOR_SERVER=test-edge \
    -v "$vector_yaml:/etc/vector/vector.yaml:ro" \
    -v "$central_sink_yaml:/etc/vector/central-sink.yaml:ro" \
    -v "$root_dir/vector/run.sh:/etc/vector/run.sh:ro" \
    -v "$root_dir/vector/vector-tests.yaml:/etc/vector/tests.yaml:ro" \
    -v "$csv:/etc/vector/repositories.csv:ro" \
    "$image" "$@"
}

for csv in "${repos_csvs[@]}"; do
  vector_run "$csv" validate --no-environment \
    /etc/vector/vector.yaml /etc/vector/central-sink.yaml
done
vector_run "$repos_csv" test /etc/vector/vector.yaml /etc/vector/tests.yaml
shellcheck "$root_dir/vector/run.sh"

# Missing optional central-forwarding credentials must not take down the local
# Prometheus exporter. A five-second timeout means Vector stayed running.
startup_log="$tmp_dir/startup.log"
set +e
timeout 5 "$runtime" run --rm \
  -e VECTOR_ORG=sjtug \
  -e VECTOR_SERVER=test-edge \
  -v "$vector_yaml:/etc/vector/vector.yaml:ro" \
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
