#!/bin/bash

set -euo pipefail

# Load S3 credentials into the environment.
set -a
# shellcheck source=/dev/null
source /secrets_s3
set +a

if [ -n "${LUG_use_proxy:-}" ] && [ "${LUG_use_proxy}" != "false" ] && [ "${LUG_use_proxy}" != "0" ]; then
    export http_proxy=http://mihomo:8080
    export https_proxy=http://mihomo:8080
    export HTTP_PROXY=http://mihomo:8080
    export HTTPS_PROXY=http://mihomo:8080
    export NO_PROXY="${NO_PROXY:-localhost,127.0.0.1,::1,s3.jcloud.sjtu.edu.cn,git.sjtu.edu.cn,static.crates.io,downloads.haskell.org,release-assets.githubusercontent.com,objects.githubusercontent.com,github-releases.githubusercontent.com}"
    export no_proxy="${no_proxy:-$NO_PROXY}"
fi

LUG_timeout="${LUG_timeout:-4h}"

# Ensure local file-backend base/buffer directories exist before running mirror-clone.
args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do
    case "${args[$i]}" in
        --file-base-path|--file-buffer-path)
            if (( i + 1 < ${#args[@]} )); then
                mkdir -p "${args[$((i + 1))]}"
            fi
            ;;
        --file-base-path=*|--file-buffer-path=*)
            mkdir -p "${args[$i]#*=}"
            ;;
    esac
done

exec timeout "${LUG_timeout}" /app/v2/mirror-clone "$@"
