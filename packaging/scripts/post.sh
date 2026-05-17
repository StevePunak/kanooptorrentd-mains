#!/usr/bin/env bash
#
# post-install hook for kanooptorrentd.
#
# Stilgar runs this with:
#   APP_ID, APP_VERSION, INSTALL_DIR, DATA_DIR  (= INSTALL_DIR in v1)
#   plus every config[] key as an env var (DOWNLOAD_DIR, LISTEN_PORT,
#   PROXY_MODE, PROXY_HOST, PROXY_PORT, PROXY_USERNAME, PROXY_PASSWORD,
#   PROXY_VERIFY_URL).
# CWD = INSTALL_DIR. Hook may run as root.
#
# Two jobs:
#   1. Seed the daemon's QSettings INI from env vars. The daemon keeps
#      reading/writing this file at runtime (PUT /admin/settings); the seed
#      just gives it sane initial values from the install form.
#   2. Build the FastAPI venv from bundled wheels (offline, no network).
#
set -euo pipefail

: "${APP_ID:?APP_ID not set}"
: "${INSTALL_DIR:?INSTALL_DIR not set}"

# ── One-shot migration: library.sqlite moved from logs/ to state/ ────────────
#
# Pre-2026-05-10 packages set XDG_DATA_HOME=$INSTALL_DIR/logs, so the daemon's
# QStandardPaths::AppLocalDataLocation resolved under logs/, putting the DB
# inside the logs subtree. The current manifest reserves logs/ for regenerable
# text via XDG_CACHE_HOME and points XDG_DATA_HOME at state/ so
# backup_paths: ["state"] does the right thing. Move any pre-existing DB files
# over before services start. Idempotent: a no-op once the new path is populated.
#
OLD_DB_DIR="$INSTALL_DIR/logs/Kanoop/kanooptorrentd"
NEW_DB_DIR="$INSTALL_DIR/state/Kanoop/kanooptorrentd"
if [[ -f "$OLD_DB_DIR/library.sqlite" && ! -f "$NEW_DB_DIR/library.sqlite" ]]; then
    mkdir -p "$NEW_DB_DIR"
    for sfx in "" "-wal" "-shm" "-journal"; do
        if [[ -f "$OLD_DB_DIR/library.sqlite$sfx" ]]; then
            mv "$OLD_DB_DIR/library.sqlite$sfx" "$NEW_DB_DIR/library.sqlite$sfx"
        fi
    done
    rmdir "$OLD_DB_DIR" 2>/dev/null || true
fi

# ── Seed the daemon INI ──────────────────────────────────────────────────────
#
# The daemon's service unit sets:
#   XDG_CONFIG_HOME=$INSTALL_DIR/state/config
# so QSettings(UserScope, "Kanoop", "kanooptorrentd") writes to
# $XDG_CONFIG_HOME/Kanoop/kanooptorrentd.ini. We pre-populate it here.
#
INI_DIR="$INSTALL_DIR/state/config/Kanoop"
INI="$INI_DIR/kanooptorrentd.ini"
mkdir -p "$INI_DIR"

# Only seed if absent — on reinstall/upgrade, stilgar's installer has already
# restored the existing INI as part of the backup_paths snapshot/restore cycle,
# and the user's runtime edits (proxy creds, library paths, rate caps, etc.)
# would be wiped if we re-wrote it from the install-form defaults in config.env.
if [[ -f "$INI" ]]; then
    echo "post.sh: INI already present at $INI — leaving as-is"
else
cat > "$INI" <<INI
[General]
download_dir=${DOWNLOAD_DIR:-$INSTALL_DIR/downloads}
resume_dir=$INSTALL_DIR/state
listen_port=${LISTEN_PORT:-6881}
control_bind_address=127.0.0.1
control_listen_port=8901

[proxy]
mode=${PROXY_MODE:-direct}
host=${PROXY_HOST:-}
port=${PROXY_PORT:-1080}
username=${PROXY_USERNAME:-}
password=${PROXY_PASSWORD:-}
verify_url=${PROXY_VERIFY_URL:-https://api.ipify.org}
INI
fi

# ── Build the FastAPI venv from bundled wheels ───────────────────────────────
#
# --copies: don't symlink the system python; venv survives a python upgrade.
# --no-index + --find-links: fully offline install from wheels we shipped.
#
if [[ ! -x "$INSTALL_DIR/web/.venv/bin/uvicorn" ]]; then
    python3 -m venv --copies "$INSTALL_DIR/web/.venv"
    "$INSTALL_DIR/web/.venv/bin/pip" install --quiet --no-index \
        --find-links="$INSTALL_DIR/web/wheels" \
        -r "$INSTALL_DIR/web/backend/requirements.txt"
fi

# ── Hand created files over to the per-app system user ───────────────────────
#
# Stilgar already chown'd the data_dirs[] tree (downloads, state, logs) to
# app-<id>:app-<id>. Files we just created inside state/ are still root-owned
# unless we fix that.
#
APP_USER="app-$APP_ID"
if id "$APP_USER" >/dev/null 2>&1; then
    chown -R "$APP_USER:$APP_USER" \
        "$INSTALL_DIR/state/config" \
        "$INSTALL_DIR/web/.venv"
    # state/Kanoop is created either by the migration above (post-upgrade) or
    # by the daemon on first run. The migration's mkdir is root-owned even
    # though the moved files keep their original ownership; reconcile here.
    if [[ -d "$INSTALL_DIR/state/Kanoop" ]]; then
        chown -R "$APP_USER:$APP_USER" "$INSTALL_DIR/state/Kanoop"
    fi
fi
