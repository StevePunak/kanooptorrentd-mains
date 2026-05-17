#!/usr/bin/env bash
#
# deploy-frontend.sh — fast hotfix path for the kanooptorrentd web portal.
#
# Builds kanooptorrentd-web/frontend and rsyncs the resulting dist/ over the
# installed copy on stilgar. No package, no UI upload, no service restart —
# the FastAPI service serves the dist as static files, and Vite emits
# hash-stamped filenames so a browser hard-refresh picks up the new bundle.
#
# Use this for frontend-only fixes. Daemon/binary changes still need a full
# package via packaging/package.sh.
#
# Caveat: the installed manifest.json's version stamp is NOT updated. If the
# user later reinstalls a real package via the appliance UI, these direct
# edits get overwritten — that's the expected lifecycle.
#
# Usage:
#     packaging/scripts/deploy-frontend.sh              # build + deploy
#     packaging/scripts/deploy-frontend.sh --no-build   # deploy existing dist/
#
# Knobs (env vars):
#     HOST       ssh target (default: stilgar)
#     DEST       remote install dir (default: /data/apps/kanooptorrentd/web/frontend/dist/)
#     APP_USER   owner the files end up as (default: app-kanooptorrentd)
#
set -euo pipefail

WORKSPACE="$(cd "$(dirname "$0")/../.." && pwd)"
WEB_REPO="$(cd "$WORKSPACE/../kanooptorrentd-web" && pwd)"

HOST="${HOST:-stilgar}"
DEST="${DEST:-/data/apps/kanooptorrentd/web/frontend/dist/}"
APP_USER="${APP_USER:-app-kanooptorrentd}"

DO_BUILD=1
[[ "${1:-}" == "--no-build" ]] && DO_BUILD=0

if [[ $DO_BUILD -eq 1 ]]; then
    echo "==> building frontend"
    ( cd "$WEB_REPO/frontend" && npm run build > /dev/null )
fi

DIST="$WEB_REPO/frontend/dist/"
[[ -d "$DIST" ]] || { echo "    ! No dist/ at $DIST"; exit 1; }

NEW_BUNDLE="$(cd "$DIST/assets" && ls index-*.js 2>/dev/null | head -1 || true)"
echo "==> deploying $DIST -> $HOST:$DEST"
echo "    bundle: ${NEW_BUNDLE:-?}"

# --rsync-path runs sudo on the receive side so we can write into the
# app-owned dir. --delete removes prior hashed assets so they don't pile up.
rsync -a --delete --rsync-path="sudo rsync" "$DIST" "$HOST:$DEST"

# rsync via sudo lands files as root; restore expected ownership.
ssh "$HOST" "sudo chown -R $APP_USER:$APP_USER ${DEST%/}"

echo "==> done. browser hard-refresh to pick up the new bundle."
