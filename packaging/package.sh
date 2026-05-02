#!/usr/bin/env bash
#
# package.sh — produce a stilgar-installable archive for kanooptorrentd.
#
# Conforms to the appliance manifest spec at ~/tmp/torrent-app-spec/. Output
# layout matches the spec example:
#
#   kanooptorrentd-<version>-<arch>.tar.gz
#   ├── manifest.json           (rendered with current version + git SHA)
#   ├── bin/kanooptorrentd
#   ├── lib/                    (Kanoop libs + Qt6 + libtorrent + libssl, …)
#   ├── web/
#   │   ├── backend/{app,requirements.txt}
#   │   ├── frontend/dist/
#   │   └── wheels/             (offline install for the FastAPI venv)
#   └── scripts/
#       └── post.sh             (seeds INI, builds web venv)
#
# Stilgar generates systemd units from manifest.services[] — apps don't ship
# their own. Stilgar handles auth via gateway-admin's session, so no signing
# step here.
#
# Run from the workspace root after building the daemon:
#
#     cmake --build build/Desktop_Qt_6_10_1-Debug
#     packaging/package.sh
#
# Output lands at dist/kanooptorrentd-<version>-<arch>.tar.gz.
#
# Knobs (env vars):
#   BUILD_DIR         CMake build dir (default build/Desktop_Qt_6_10_1-Debug)
#   OUT_DIR           Where to drop the archive (default dist/)
#   PYTHON_VERSION    Target Python (default 3.11)
#   VERSION           Override version string (default: git describe → 0.0.0)
#   APP_MANIFEST_PY   Path to the spec's app_manifest.py for local validation
#                     (default ~/tmp/torrent-app-spec/app_manifest.py)
#
set -euo pipefail

# ── Identity ─────────────────────────────────────────────────────────────────
APP_ID="kanooptorrentd"
APP_NAME="Torrent Daemon"
APP_DESC="Headless BitTorrent daemon with React/FastAPI admin UI"
APP_VENDOR="Stephen Punak"

# Web port the FastAPI service listens on (upstream of nginx). Hardcoded so
# both the systemd unit args and web_ui.port stay in sync; not exposed in
# the install form.
WEB_PORT=8080

# ── Locations ────────────────────────────────────────────────────────────────
WORKSPACE="$(cd "$(dirname "$0")/.." && pwd)"
DAEMON_REPO="$WORKSPACE/KanoopTorrentD"
WEB_REPO="$(cd "$WORKSPACE/../kanooptorrentd-web" && pwd)"
PACKAGING="$WORKSPACE/packaging"

BUILD_DIR="${BUILD_DIR:-$WORKSPACE/build/Desktop_Qt_6_10_1-Debug}"
DAEMON_BIN="$BUILD_DIR/KanoopTorrentD/kanooptorrentd"
KANOOP_LIBS_GLOB=("$BUILD_DIR"/Kanoop{Common,Database,Protocol,Torrent}Qt/libKanoop*.so*)

OUT_DIR="${OUT_DIR:-$WORKSPACE/dist}"
PYTHON_VERSION="${PYTHON_VERSION:-3.11}"
APP_MANIFEST_PY="${APP_MANIFEST_PY:-$HOME/tmp/torrent-app-spec/app_manifest.py}"

# ── Version ──────────────────────────────────────────────────────────────────
VERSION="${VERSION:-$(git -C "$DAEMON_REPO" describe --tags --always --dirty 2>/dev/null || echo "0.0.0")}"
GIT_SHA="$(git -C "$DAEMON_REPO" rev-parse --short HEAD)"
BUILT_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
ARCH="$(uname -m)"

# Spec validates version as strict semver (\d+\.\d+\.\d+(?:[-+]…)?). If
# git-describe gave us a non-semver tag (or just a SHA), fall back to 0.0.0
# so the manifest validates.
if ! [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.\-]+)?$ ]]; then
    VERSION="0.0.0+$GIT_SHA"
fi

ARCHIVE_NAME="${APP_ID}-${VERSION}-${ARCH}.tar.gz"
STAGE="$(mktemp -d -t ktd-pkg.XXXXXX)"
trap 'rm -rf "$STAGE"' EXIT

echo "==> Workspace : $WORKSPACE"
echo "==> Build dir : $BUILD_DIR"
echo "==> Web repo  : $WEB_REPO"
echo "==> Stage     : $STAGE"
echo "==> Version   : $VERSION ($GIT_SHA)"
echo "==> Target    : linux/$ARCH"

mkdir -p "$STAGE"/{bin,lib,web/{backend,frontend/dist,wheels},scripts}

# ── 1. Daemon binary ─────────────────────────────────────────────────────────
echo "==> [1/8] daemon binary"
[[ -x "$DAEMON_BIN" ]] || {
    echo "    ! Daemon not built at $DAEMON_BIN"
    echo "    ! Run: cmake --build $BUILD_DIR"
    exit 1
}
cp "$DAEMON_BIN" "$STAGE/bin/"

# ── 2. Kanoop submodule libs ─────────────────────────────────────────────────
echo "==> [2/8] Kanoop submodule libs"
copied_kanoop=0
for lib in "${KANOOP_LIBS_GLOB[@]}"; do
    [[ -e "$lib" ]] || continue
    cp -P "$lib" "$STAGE/lib/"
    copied_kanoop=$((copied_kanoop + 1))
done
[[ $copied_kanoop -gt 0 ]] || { echo "    ! No KanoopXxxQt .so found in $BUILD_DIR"; exit 1; }
echo "    + $copied_kanoop files"

# ── 3. Bundled third-party libs (Qt6, libtorrent, …) ─────────────────────────
echo "==> [3/8] third-party libs"
copied_third=0
while IFS= read -r line; do
    [[ "$line" =~ \=\>[[:space:]]+([^[:space:]]+) ]] || continue
    src="${BASH_REMATCH[1]}"
    [[ "$src" == "not" || -z "$src" ]] && continue
    [[ -e "$src" ]] || continue
    base="$(basename "$src")"
    case "$base" in
        libQt6*|libtorrent-rasterbar*|libssl*|libcrypto*|libstdc++*|libgcc_s*|libicu*)
            real="$(readlink -f "$src")"
            cp "$real" "$STAGE/lib/$(basename "$real")"
            [[ "$base" != "$(basename "$real")" ]] && \
                ln -sf "$(basename "$real")" "$STAGE/lib/$base"
            copied_third=$((copied_third + 1))
            ;;
    esac
done < <(ldd "$DAEMON_BIN")
echo "    + $copied_third files"

# ── 4. Frontend ──────────────────────────────────────────────────────────────
echo "==> [4/8] frontend (npm run build)"
( cd "$WEB_REPO/frontend" && npm run build > /dev/null )
cp -r "$WEB_REPO/frontend/dist/." "$STAGE/web/frontend/dist/"

# ── 5. FastAPI source ────────────────────────────────────────────────────────
echo "==> [5/8] FastAPI source"
cp -r "$WEB_REPO/backend/app" "$STAGE/web/backend/"
cp "$WEB_REPO/backend/requirements.txt" "$STAGE/web/backend/"

# ── 6. FastAPI wheels (offline install) ──────────────────────────────────────
echo "==> [6/8] FastAPI wheels (py$PYTHON_VERSION / aarch64)"
pip download \
    -r "$WEB_REPO/backend/requirements.txt" \
    -d "$STAGE/web/wheels" \
    --platform manylinux2014_aarch64 \
    --only-binary=:all: \
    --python-version "$PYTHON_VERSION" \
    > "$STAGE/web/wheels/.download.log" 2>&1 || {
        echo "    ! pip download failed; see $STAGE/web/wheels/.download.log"
        cat "$STAGE/web/wheels/.download.log"
        exit 1
    }
rm -f "$STAGE/web/wheels/.download.log"
echo "    + $(ls "$STAGE/web/wheels" | wc -l) wheels"

# ── 7. Hook scripts ──────────────────────────────────────────────────────────
echo "==> [7/8] hook scripts"
cp "$PACKAGING/scripts"/*.sh "$STAGE/scripts/"
chmod +x "$STAGE/scripts"/*.sh

# ── 8. manifest.json ─────────────────────────────────────────────────────────
echo "==> [8/8] manifest.json"

# Service unit env: pin LD_LIBRARY_PATH at the bundled libs, point QSettings
# (XDG_CONFIG_HOME) at state/config so post.sh's seeded INI is found, and
# point Log/AppLocalDataLocation (XDG_DATA_HOME) at logs/.
INSTALL_PATH="/data/apps/$APP_ID"

cat > "$STAGE/manifest.json" <<MANIFEST
{
  "schema_version": 1,
  "id": "$APP_ID",
  "name": "$APP_NAME",
  "version": "$VERSION",
  "description": "$APP_DESC",
  "vendor": "$APP_VENDOR",
  "compatibility": {
    "target_arch": "aarch64",
    "min_appliance_version": "1.0.0"
  },
  "services": [
    {
      "name": "daemon",
      "exec": "bin/kanooptorrentd",
      "restart": "on-failure",
      "type": "simple",
      "environment": {
        "LD_LIBRARY_PATH": "$INSTALL_PATH/lib",
        "XDG_CONFIG_HOME": "$INSTALL_PATH/state/config",
        "XDG_DATA_HOME":   "$INSTALL_PATH/logs"
      }
    },
    {
      "name": "web",
      "exec": "web/.venv/bin/uvicorn",
      "args": ["app.main:app", "--host", "127.0.0.1", "--port", "$WEB_PORT"],
      "working_dir": "$INSTALL_PATH/web/backend",
      "requires": ["daemon"],
      "restart": "on-failure",
      "type": "simple",
      "environment": {
        "DAEMON_BASE_URL": "http://127.0.0.1:8901",
        "XDG_DATA_HOME":   "$INSTALL_PATH/logs"
      }
    }
  ],
  "web_ui": {
    "service": "web",
    "port": $WEB_PORT,
    "strip_prefix": true,
    "requires_admin": true
  },
  "data_dirs": ["downloads", "state", "logs"],
  "config": [
    {
      "key": "DOWNLOAD_DIR",
      "label": "Downloads directory",
      "type": "path",
      "default": "$INSTALL_PATH/downloads",
      "required": true,
      "description": "Where in-progress and completed downloads are stored. Override to point at a NAS mount."
    },
    {
      "key": "LISTEN_PORT",
      "label": "BitTorrent listen port",
      "type": "int",
      "default": 6881,
      "min": 1024,
      "max": 65535,
      "description": "Port libtorrent listens on for incoming peer connections. Forward this on your router for better connectivity."
    },
    {
      "key": "PROXY_MODE",
      "label": "Proxy mode",
      "type": "select",
      "choices": ["direct", "socks5_strict"],
      "default": "direct",
      "description": "In socks5_strict mode the daemon refuses to torrent until the SOCKS5 proxy is verified reachable."
    },
    {
      "key": "PROXY_HOST",
      "label": "SOCKS5 host",
      "type": "string"
    },
    {
      "key": "PROXY_PORT",
      "label": "SOCKS5 port",
      "type": "int",
      "default": 1080,
      "min": 1,
      "max": 65535
    },
    {
      "key": "PROXY_USERNAME",
      "label": "SOCKS5 username",
      "type": "string"
    },
    {
      "key": "PROXY_PASSWORD",
      "label": "SOCKS5 password",
      "type": "password",
      "secret": true
    },
    {
      "key": "PROXY_VERIFY_URL",
      "label": "Proxy verify URL",
      "type": "string",
      "default": "https://api.ipify.org",
      "description": "Endpoint the verifier hits through the proxy to confirm reachability and the visible exit IP."
    }
  ],
  "hooks": {
    "post_install": "scripts/post.sh"
  },
  "health": {
    "service": "web",
    "url": "/api/health",
    "expected_status": 200,
    "interval_seconds": 30
  }
}
MANIFEST

# Sanity-check JSON.
python3 -m json.tool < "$STAGE/manifest.json" > /dev/null

# Validate against the spec if app_manifest.py is reachable.
if [[ -f "$APP_MANIFEST_PY" ]]; then
    spec_dir="$(dirname "$APP_MANIFEST_PY")"
    python3 - <<PY
import sys, json
sys.path.insert(0, "$spec_dir")
from app_manifest import AppManifest
with open("$STAGE/manifest.json") as f:
    AppManifest.model_validate(json.load(f))
print("    + manifest validates against AppManifest schema")
PY
else
    echo "    ! app_manifest.py not at $APP_MANIFEST_PY — skipping validation"
fi

# ── Tar ──────────────────────────────────────────────────────────────────────
mkdir -p "$OUT_DIR"
( cd "$STAGE" && tar czf "$OUT_DIR/$ARCHIVE_NAME" . )

echo
echo "==> Done"
echo "    archive : $OUT_DIR/$ARCHIVE_NAME"
echo "    size    : $(du -h "$OUT_DIR/$ARCHIVE_NAME" | cut -f1)"
echo "    sha256  : $(sha256sum "$OUT_DIR/$ARCHIVE_NAME" | cut -d' ' -f1)"
