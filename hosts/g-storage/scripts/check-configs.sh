#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
cd "$ROOT"

nix build --option warn-dirty false --no-link \
  .#systemConfigs.g-storage

echo "g-storage system-manager profile validated"
