#!/bin/bash

set -euo pipefail

# Proxy api.github.com / github.com via mihomo while bypassing the proxy for
# SJTU S3 and Fastly GitHub CDN hosts (which connect directly over IPv6 via
# container AddHost entries).
export http_proxy=http://mihomo:8080
export https_proxy=http://mihomo:8080
export HTTP_PROXY=http://mihomo:8080
export HTTPS_PROXY=http://mihomo:8080
export NO_PROXY="${NO_PROXY:-localhost,127.0.0.1,::1,s3.jcloud.sjtu.edu.cn,git.sjtu.edu.cn,release-assets.githubusercontent.com,objects.githubusercontent.com,github-releases.githubusercontent.com}"
export no_proxy="${no_proxy:-$NO_PROXY}"

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null 2>&1 && pwd )"

"$DIR/mirror-clone-v2.sh" --workers 4 --target-type s3 --s3-prefix "github-release/$1" --s3-buffer-path /var/cache --s3-scan-metadata --print-plan 100 github-release --repo "$1" --version-to-retain "$2"
