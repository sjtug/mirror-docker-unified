#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
cd "$ROOT"

nix build --option warn-dirty false --no-link \
  .#checks.x86_64-linux.g-storage-configs \
  .#systemConfigs.g-storage

echo "g-storage monitoring configs and system-manager profile validated"
