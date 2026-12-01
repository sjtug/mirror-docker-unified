#!/bin/bash

set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null 2>&1 && pwd )"

resolve_site_config() {
  local site="$1"
  local config_dir="${MIRRORZ_CONFIG_DIR:-}"
  printf '%s/config.%s.toml\n' "$config_dir" "$site"
}

main() {
  curl -sSLf https://mirror.sjtu.edu.cn/lug/v1/manager/summary > /tmp/siyuan-summary.json
  curl -sSLf https://mirrors.sjtug.sjtu.edu.cn/lug/v1/manager/summary > /tmp/zhiyuan-summary.json
  local ftp_args=()
  if curl -sSLf https://ftp.sjtu.edu.cn/sisyphus/v1/manager/summary > /tmp/ftp-summary.json; then
    ftp_args+=(--ftp-summary /tmp/ftp-summary.json)
  fi
  curl -sSLf https://sjtug-portal-1251836446.file.myqcloud.com/tags/mirror-help/index.xml > /tmp/help.xml
  curl -sSLf https://mirrorz.org/static/json/cname.json > /tmp/cname.json

  local siyuan_config zhiyuan_config ftp_config
  siyuan_config="$(resolve_site_config siyuan)"
  zhiyuan_config="$(resolve_site_config zhiyuan)"
  ftp_config="$(resolve_site_config ftp)"
  if [ -f "$ftp_config" ]; then
    ftp_args+=(--ftp-config "$ftp_config")
  fi

  "$DIR/mirrorz.py" "${ftp_args[@]}" "$DIR/mirrorz/siyuan.json" "$siyuan_config" /tmp/siyuan-summary.json /tmp/help.xml /tmp/cname.json > /mirrorz/siyuan.json
  "$DIR/mirrorz.py" "${ftp_args[@]}" "$DIR/mirrorz/zhiyuan.json" "$zhiyuan_config" /tmp/zhiyuan-summary.json /tmp/help.xml /tmp/cname.json > /mirrorz/zhiyuan.json
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
