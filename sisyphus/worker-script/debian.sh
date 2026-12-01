#!/bin/bash

set -e

cd /app/archvsync

export LOGNAME=

cat > /app/archvsync/etc/ftpsync.conf <<EOF
MIRRORNAME="mirror.sjtu.edu.cn"
TO="$LUG_path"
MAILTO=""
# HUB=false

RSYNC_HOST="$LUG_source"
RSYNC_PATH="debian"
# RSYNC_USER=
# RSYNC_PASSWORD=

INFO_MAINTAINER="Shanghai Jiao Tong University Linux User Group <sjtug-mirror-maintainers@googlegroups.com>"
INFO_SPONSOR="SJTU NIC <https://net.sjtu.edu.cn>"
INFO_COUNTRY="CN"
INFO_LOCATION="Shanghai"
INFO_THROUGHPUT="1Gb"

# ARCH_INCLUDE=
ARCH_EXCLUDE="${LUG_arch_exclude:-}"
EXCLUDE="${LUG_rsync_extra_flags:-}"

LOGDIR="/var/log/ftpsync"
EOF

# Sisyphus guarantees a single container instance per worker. Any pre-existing
# ftpsync lockfile under $LUG_path is leftover from an aborted container run and
# can collide with a low PID inside the new container's PID namespace.
for lockfile in \
    "$LUG_path/Archive-Update-in-Progress-mirror.sjtu.edu.cn" \
    "$LUG_path/Archive-Update-Required-mirror.sjtu.edu.cn"; do
    if [ -e "$lockfile" ]; then
        echo "Removing stale ftpsync lockfile: $lockfile (contents: $(tr '\n' ' ' < "$lockfile" 2>/dev/null || echo unreadable))" >&2
        rm -f "$lockfile"
    fi
done

/app/archvsync/bin/ftpsync sync:all
