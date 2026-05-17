#!/usr/bin/env bash
#
# deploy-daemon.sh — fast hotfix path for the kanooptorrentd daemon on stilgar.
#
# rsyncs the freshly-built aarch64 daemon binary AND the four Kanoop submodule
# .so libs to stilgar, restarts the daemon systemd unit. ~5-10s per deploy,
# no package, no UI upload.
#
# Bundles the libs by default. The daemon binary frequently picks up new
# methods from a Kanoop class as work proceeds (we hit a `TorrentClient::
# setUtpEnabled` undefined-symbol crash on 2026-05-09 by pushing only the
# binary). Bundling the libs every time costs a few seconds and prevents
# the daemon from refusing to start.
#
# Use this for daemon-only fixes (C++ source changes that don't justify the
# full package.sh archive). Frontend/backend hotfixes have their own scripts.
#
# Usage:
#     packaging/scripts/deploy-daemon.sh                  # binary + libs + restart
#     packaging/scripts/deploy-daemon.sh --no-libs        # binary only (rare, only if sure no Kanoop ABI changed)
#     packaging/scripts/deploy-daemon.sh --no-restart     # rsync only
#
# Knobs (env vars):
#     HOST       ssh target (default: stilgar)
#     INSTALL    install root with trailing slash (default: /data/apps/kanooptorrentd/)
#     APP_USER   owner the files end up as (default: app-kanooptorrentd)
#     SERVICE    systemd unit to restart (default: app-kanooptorrentd-daemon.service)
#     WEB_SERVICE web systemd unit to also restart so it reconnects to the new
#                daemon (default: app-kanooptorrentd-web.service). Stilgar's
#                manifest declares web requires daemon, but that only affects
#                start-ordering — restarting daemon does not cascade to web,
#                leaving FastAPI with stale httpx connections. Empty disables.
#     BUILD_DIR  cmake build dir; if unset, prefers Release then Debug under build/Raspberry_PI_4-*
#
set -euo pipefail

WORKSPACE="$(cd "$(dirname "$0")/../.." && pwd)"

# Auto-pick the build dir: prefer Release (smaller, the user's chosen mode for
# stilgar), fall back to Debug. Override with BUILD_DIR if needed.
#
# Use the unversioned `kanooptorrentd` symlink that CMake places next to the
# versioned binary. CMake bakes the project version into the executable name
# (e.g. kanooptorrentd-0.1.1) so a hardcoded version path goes stale every
# time the version bumps; following the symlink keeps the script future-proof.
BUILD_DIR="${BUILD_DIR:-}"
if [[ -z "$BUILD_DIR" ]]; then
    for candidate in \
        "$WORKSPACE/build/Raspberry_PI_4-Release" \
        "$WORKSPACE/build/Raspberry_PI_4-Debug"
    do
        if [[ -L "$candidate/KanoopTorrentD/kanooptorrentd" ]]; then
            BUILD_DIR="$candidate"
            break
        fi
    done
fi
[[ -d "$BUILD_DIR" ]] || { echo "    ! No usable BUILD_DIR found (set BUILD_DIR=…)"; exit 1; }

DAEMON_SRC="$BUILD_DIR/KanoopTorrentD/kanooptorrentd"

HOST="${HOST:-stilgar}"
INSTALL="${INSTALL:-/data/apps/kanooptorrentd/}"
APP_USER="${APP_USER:-app-kanooptorrentd}"
SERVICE="${SERVICE:-app-kanooptorrentd-daemon.service}"
WEB_SERVICE="${WEB_SERVICE-app-kanooptorrentd-web.service}"  # ${VAR-} preserves empty override

DO_LIBS=1
DO_RESTART=1
for arg in "$@"; do
    case "$arg" in
        --no-libs)    DO_LIBS=0 ;;
        --no-restart) DO_RESTART=0 ;;
        *) echo "    ! Unknown arg: $arg"; exit 1 ;;
    esac
done

# Sanity-check the binary: must exist and be aarch64.
[[ -f "$DAEMON_SRC" ]] || { echo "    ! Daemon not built at $DAEMON_SRC"; exit 1; }
case "$(file -bL "$DAEMON_SRC")" in
    *"ARM aarch64"*) ;;
    *) echo "    ! Daemon at $DAEMON_SRC is not an aarch64 ELF (cross-compile env not sourced?)"; exit 1 ;;
esac

echo "==> build dir : $BUILD_DIR"
echo "==> daemon    : $(stat -c '%y %s' "$DAEMON_SRC")"

echo "==> deploying daemon binary -> $HOST:${INSTALL}bin/kanooptorrentd"
# -L follows the local symlink so the actual ELF lands as a regular file on
# stilgar (the install layout there has bin/kanooptorrentd as a real file,
# not a symlink to a versioned name).
rsync -aL --rsync-path="sudo rsync" "$DAEMON_SRC" "$HOST:${INSTALL}bin/kanooptorrentd"

if [[ $DO_LIBS -eq 1 ]]; then
    # Realpath .so files only; symlinks are already in place from the initial
    # install (libKanoopCommonQt.so → .so.1 → .so.2.1.1 etc).
    libs=(
        "$BUILD_DIR/KanoopCommonQt/libKanoopCommonQt.so.2.1.1"
        "$BUILD_DIR/KanoopDatabaseQt/libKanoopDatabaseQt.so.1.1.1"
        "$BUILD_DIR/KanoopProtocolQt/libKanoopProtocolQt.so.1.2.3"
        "$BUILD_DIR/KanoopTorrentQt/libKanoopTorrentQt.so.0.1.0"
    )
    for lib in "${libs[@]}"; do
        [[ -f "$lib" ]] || { echo "    ! missing $lib"; exit 1; }
    done
    echo "==> deploying Kanoop libs -> $HOST:${INSTALL}lib/"
    rsync -a --rsync-path="sudo rsync" "${libs[@]}" "$HOST:${INSTALL}lib/"
fi

# rsync via sudo lands files as root; restore expected ownership and exec bit.
ssh "$HOST" "sudo chown $APP_USER:$APP_USER ${INSTALL}bin/kanooptorrentd ${INSTALL}lib/libKanoop*.so.* && sudo chmod +x ${INSTALL}bin/kanooptorrentd"

restart_unit() {
    local unit="$1"
    echo "==> restarting $unit"
    ssh "$HOST" "sudo systemctl restart $unit"
    sleep 2
    local active
    active="$(ssh "$HOST" "systemctl is-active $unit" 2>/dev/null || true)"
    if [[ "$active" != "active" ]]; then
        echo "    ! $unit not active after restart (state: $active)"
        echo "    ! Recent logs:"
        ssh "$HOST" "sudo journalctl -u $unit -n 30 --no-pager"
        exit 1
    fi
    echo "    + $unit active"
}

if [[ $DO_RESTART -eq 1 ]]; then
    restart_unit "$SERVICE"
    # Web depends on the daemon's HTTP API; restart it too so FastAPI's httpx
    # connection pool drops any sockets that pointed at the old daemon process.
    if [[ -n "$WEB_SERVICE" ]]; then
        restart_unit "$WEB_SERVICE"
    fi
fi

echo "==> done."
