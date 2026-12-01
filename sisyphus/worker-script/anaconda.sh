#!/bin/bash

set -uo pipefail

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null 2>&1 && pwd )"

# Run both stages independently so a transient failure or timeout in `pkgs`
# does not starve `cloud` (`conda-forge`, `bioconda`, `pytorch`).
rc_pkgs=0
echo "[$(date -u +%FT%TZ)] anaconda: starting anaconda/pkgs stage"
"$DIR/mirror-clone-v2.sh" --target-type s3 --s3-prefix anaconda/pkgs \
    "$@" conda "$DIR/conda.pkgs.yaml" || rc_pkgs=$?
echo "[$(date -u +%FT%TZ)] anaconda: finished anaconda/pkgs stage (exit=${rc_pkgs})"

rc_cloud=0
echo "[$(date -u +%FT%TZ)] anaconda: starting anaconda/cloud stage"
"$DIR/mirror-clone-v2.sh" --target-type s3 --s3-prefix anaconda/cloud \
    "$@" conda "$DIR/conda.cloud.yaml" || rc_cloud=$?
echo "[$(date -u +%FT%TZ)] anaconda: finished anaconda/cloud stage (exit=${rc_cloud})"

# Preserve timeout exit code (124) if either stage timed out so Sisyphus classifies
# the outcome as Timeout rather than generic Fail.
if [ "$rc_pkgs" -eq 124 ] || [ "$rc_cloud" -eq 124 ]; then
    exit 124
fi
if [ "$rc_pkgs" -ne 0 ]; then
    exit "$rc_pkgs"
fi
exit "$rc_cloud"
