#!/usr/bin/env bash
#
# deploy-backend.sh — fast hotfix path for the FastAPI backend on stilgar.
#
# Rsyncs kanooptorrentd-web/backend/app/ over the installed copy on stilgar
# and restarts the web systemd unit. ~5-10s, no package, no UI upload.
#
# Use this for FastAPI/Pydantic-side fixes where only files under
# `backend/app/` changed. If you touched `requirements.txt`, the bundled
# wheels and venv on the appliance won't have the new deps — package.sh is
# the only way to regenerate those, so this script refuses to run when
# requirements.txt has been modified vs. the installed copy.
#
# Usage:
#     packaging/scripts/deploy-backend.sh                # rsync + restart
#     packaging/scripts/deploy-backend.sh --no-restart   # rsync only
#
# Knobs (env vars):
#     HOST       ssh target (default: stilgar)
#     DEST       remote backend dir (default: /data/apps/kanooptorrentd/web/backend/)
#     APP_USER   owner the files end up as (default: app-kanooptorrentd)
#     SERVICE    systemd unit to restart (default: app-kanooptorrentd-web.service)
#
set -euo pipefail

WORKSPACE="$(cd "$(dirname "$0")/../.." && pwd)"
WEB_REPO="$(cd "$WORKSPACE/../kanooptorrentd-web" && pwd)"

HOST="${HOST:-stilgar}"
DEST="${DEST:-/data/apps/kanooptorrentd/web/backend/}"
APP_USER="${APP_USER:-app-kanooptorrentd}"
SERVICE="${SERVICE:-app-kanooptorrentd-web.service}"

DO_RESTART=1
[[ "${1:-}" == "--no-restart" ]] && DO_RESTART=0

SRC_APP="$WEB_REPO/backend/app/"
[[ -d "$SRC_APP" ]] || { echo "    ! No app/ at $SRC_APP"; exit 1; }

# requirements.txt drift means the appliance venv is out of date — direct
# rsync of app/ would push code that imports modules that aren't installed.
# Bail rather than ship a broken service.
LOCAL_REQ="$WEB_REPO/backend/requirements.txt"
if [[ -f "$LOCAL_REQ" ]]; then
    LOCAL_HASH="$(sha256sum "$LOCAL_REQ" | cut -d' ' -f1)"
    REMOTE_HASH="$(ssh "$HOST" "sha256sum ${DEST}requirements.txt 2>/dev/null | cut -d' ' -f1" || true)"
    if [[ -n "$REMOTE_HASH" && "$LOCAL_HASH" != "$REMOTE_HASH" ]]; then
        echo "    ! requirements.txt differs between local and stilgar."
        echo "    ! New deps need a real package install (rebuilds the venv)."
        echo "    ! Refusing to ship code that may import un-installed modules."
        exit 1
    fi
fi

echo "==> deploying $SRC_APP -> $HOST:${DEST}app/"
rsync -a --delete --rsync-path="sudo rsync" "$SRC_APP" "$HOST:${DEST}app/"

ssh "$HOST" "sudo chown -R $APP_USER:$APP_USER ${DEST%/}/app"

if [[ $DO_RESTART -eq 1 ]]; then
    echo "==> restarting $SERVICE"
    ssh "$HOST" "sudo systemctl restart $SERVICE"
    # Brief health probe so we notice an obvious failure (import error,
    # syntax bug) before the user does.
    sleep 1
    ACTIVE="$(ssh "$HOST" "systemctl is-active $SERVICE" 2>/dev/null || true)"
    if [[ "$ACTIVE" != "active" ]]; then
        echo "    ! $SERVICE not active after restart (state: $ACTIVE)"
        echo "    ! Recent logs:"
        ssh "$HOST" "sudo journalctl -u $SERVICE -n 20 --no-pager"
        exit 1
    fi
    echo "    + $SERVICE active"
fi

echo "==> done."
