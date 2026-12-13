#!/bin/bash
# Shared helpers for relocatable mirror-workers scripts.

is_truthy() {
  case "${1,,}" in
    1 | true | yes | on) return 0 ;;
    *) return 1 ;;
  esac
}

# Safely load KEY=VALUE dotenv files (optionally prefixed with `export `)
# without `eval` or `xargs` word-splitting.
load_dotenv_file() {
  local file="$1"
  if [ ! -r "$file" ]; then
    echo "mirror-workers: credential file not readable: $file" >&2
    return 1
  fi
  local line key val
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"
    # Skip blank lines and comments.
    [[ "$line" =~ ^[[:space:]]*($|#) ]] && continue
    line="${line#export }"
    line="${line#export$'	'}"
    if [[ "$line" != *=* ]]; then
      continue
    fi
    key="${line%%=*}"
    val="${line#*=}"
    # Trim surrounding whitespace around key.
    key="${key#"'${key%%[![:space:]]*}'"}"
    key="${key%"'${key##*[![:space:]]}'"}"
    if [[ ! "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
      echo "mirror-workers: ignoring invalid env key '$key' in $file" >&2
      continue
    fi
    # Strip matching single or double quotes.
    if [[ "$val" == \"*\" && ${#val} -ge 2 ]]; then
      val="${val:1:${#val}-2}"
    elif [[ "$val" == \'*\' && ${#val} -ge 2 ]]; then
      val="${val:1:${#val}-2}"
    fi
    export "$key=$val"
  done < "$file"
}

apply_http_proxy() {
  local force="${1:-0}"
  if [ "$force" = "1" ] || is_truthy "${SISYPHUS_use_proxy:-}"; then
    local proxy="${MIRROR_HTTP_PROXY:?MIRROR_HTTP_PROXY is required when proxy is enabled}"
    export http_proxy="$proxy"
    export https_proxy="$proxy"
    export HTTP_PROXY="$proxy"
    export HTTPS_PROXY="$proxy"
    if [ -n "${NO_PROXY:-}" ]; then
      export no_proxy="${no_proxy:-$NO_PROXY}"
    fi
  fi
}

apply_socks_proxy() {
  if is_truthy "${SISYPHUS_use_proxy:-}"; then
    export SOCKS5_PROXY="${MIRROR_SOCKS_PROXY:?MIRROR_SOCKS_PROXY is required when proxy is enabled}"
  fi
}

apply_rsync_proxy() {
  if is_truthy "${SISYPHUS_use_proxy:-}"; then
    export RSYNC_PROXY="${MIRROR_RSYNC_PROXY:?MIRROR_RSYNC_PROXY is required when proxy is enabled}"
  fi
}
