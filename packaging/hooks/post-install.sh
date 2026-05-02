#!/usr/bin/env bash
#
# Runs once after stilgar has extracted the bundle to ${INSTALL} and rendered
# the systemd unit templates. Stilgar passes the resolved paths in env.
#
set -euo pipefail

: "${INSTALL:?INSTALL not set}"
: "${PERSIST:?PERSIST not set}"

DATA="$PERSIST/apps/kanooptorrentd/data"
CONFIG="$PERSIST/apps/kanooptorrentd/config"
LOGS="$PERSIST/apps/kanooptorrentd/logs"

# Persistent dirs (stilgar may already have created the parents)
mkdir -p "$DATA"/{Kanoop/kanooptorrentd/{downloads,resume},kanooptorrentd-web} \
         "$CONFIG/Kanoop" \
         "$LOGS"

# Set up the FastAPI venv from bundled wheels — fully offline, no network.
# Uses --copies so the venv survives a move (we don't move it, but it's
# cheap insurance against the install path ever shifting).
if [[ ! -x "$INSTALL/web/.venv/bin/uvicorn" ]]; then
    python3 -m venv --copies "$INSTALL/web/.venv"
    "$INSTALL/web/.venv/bin/pip" install --quiet --no-index \
        --find-links="$INSTALL/web/wheels" \
        -r "$INSTALL/web/backend/requirements.txt"
fi

# Best-effort ownership fix; stilgar may run hooks as root.
if id stilgar >/dev/null 2>&1; then
    chown -R stilgar:stilgar "$DATA" "$CONFIG" "$LOGS" "$INSTALL/web/.venv" || true
fi
