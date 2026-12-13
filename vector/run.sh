#!/bin/sh
set -eu

tls_dir=/etc/mirrorz/vector/tls
central_sink=/etc/vector/central-sink.yaml
mode=${VECTOR_CENTRAL_FORWARDING_MODE:-}
if [ -z "$mode" ]; then
  if [ "${VECTOR_REQUIRE_CENTRAL_FORWARDING:-false}" = true ]; then
    mode=required
  else
    mode=optional
  fi
fi

set -- --config /etc/vector/vector.yaml

case "$mode" in
  disabled)
    echo "Vector central forwarding disabled by configuration; local metrics remain enabled"
    ;;
  optional|required)
    if [ -r "$central_sink" ] && \
       [ -r "$tls_dir/ca.crt" ] && \
       [ -r "$tls_dir/client.crt" ] && \
       [ -r "$tls_dir/client.key" ]; then
      echo "Vector central forwarding enabled ($mode): mTLS credentials are present"
      set -- "$@" --config "$central_sink"
    elif [ "$mode" = required ]; then
      echo "Vector central forwarding required, but sink config or mTLS credentials are incomplete in $tls_dir" >&2
      exit 78
    else
      echo "Vector central forwarding disabled (optional): sink config or mTLS credentials are incomplete; local metrics remain enabled" >&2
    fi
    ;;
  *)
    echo "Invalid VECTOR_CENTRAL_FORWARDING_MODE: $mode (expected disabled|optional|required)" >&2
    exit 64
    ;;
esac

exec vector "$@" --require-healthy true
