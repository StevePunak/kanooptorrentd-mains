#!/usr/bin/env bash
#
# pre-backup hook for kanooptorrentd.
#
# Quiesce the daemon so the gateway's tar of state/ captures a consistent
# SQLite + INI snapshot. `systemctl stop` returns when the unit is *asked*
# to stop, not when the daemon process has finished flushing its WAL and
# exited — so we poll `is-active` until the unit is fully inactive (or
# until the timeout fires, in which case we fail loudly so the gateway's
# strict-mode aborts the whole backup rather than tarring a live DB).
#
# Stilgar runs this with the same env shape as post.sh:
#   APP_ID, APP_VERSION, INSTALL_DIR, DATA_DIR  (= INSTALL_DIR in v1)
#   plus every config[] key as an env var.
# CWD = INSTALL_DIR. Hook may run as root.

set -euo pipefail

UNIT="app-${APP_ID}-daemon.service"
TIMEOUT=30

systemctl stop "$UNIT"

deadline=$(( $(date +%s) + TIMEOUT ))
while true; do
    state=$(systemctl is-active "$UNIT" 2>/dev/null || true)
    if [ "$state" = "inactive" ] || [ "$state" = "failed" ]; then
        exit 0
    fi
    if [ "$(date +%s)" -ge "$deadline" ]; then
        echo "pre-backup: $UNIT still $state after ${TIMEOUT}s — aborting backup" >&2
        exit 1
    fi
    sleep 1
done
