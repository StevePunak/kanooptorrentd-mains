#!/usr/bin/env bash
#
# package.sh — produce a stilgar-installable archive for kanooptorrentd.
#
# Bundles the daemon binary + Kanoop submodule libs + Qt6 + libtorrent +
# the FastAPI backend (with its wheels) + the built React frontend + the
# systemd unit templates + post/pre hooks, plus a manifest.json signed
# with the developer key.
#
# Run from the workspace root after building the daemon and (optionally) the
# frontend. Build first:
#
#     cmake --build build/Desktop_Qt_6_10_1-Debug
#
# Then:
#
#     packaging/package.sh
#
# Output lands at dist/kanooptorrentd-<version>-<arch>.tgz.
#
# Knobs (env vars):
#   BUILD_DIR         CMake build dir (default build/Desktop_Qt_6_10_1-Debug)
#   OUT_DIR           Where to drop the archive (default dist/)
#   KTD_SIGNING_KEY   PEM-format private key (default ~/.ssh/stilgar-vendor.key)
#   PYTHON_VERSION    Target Python (default 3.11)
#   VERSION           Override the version string (default: git describe)
#
set -euo pipefail

# ── Locations ────────────────────────────────────────────────────────────────
WORKSPACE="$(cd "$(dirname "$0")/.." && pwd)"
DAEMON_REPO="$WORKSPACE/KanoopTorrentD"
WEB_REPO="$(cd "$WORKSPACE/../kanooptorrentd-web" && pwd)"
PACKAGING="$WORKSPACE/packaging"

BUILD_DIR="${BUILD_DIR:-$WORKSPACE/build/Desktop_Qt_6_10_1-Debug}"
DAEMON_BIN="$BUILD_DIR/KanoopTorrentD/kanooptorrentd"
KANOOP_LIBS_GLOB=("$BUILD_DIR"/Kanoop{Common,Database,Protocol,Torrent}Qt/libKanoop*.so*)

OUT_DIR="${OUT_DIR:-$WORKSPACE/dist}"
SIGNING_KEY="${KTD_SIGNING_KEY:-$HOME/.ssh/stilgar-vendor.key}"
PYTHON_VERSION="${PYTHON_VERSION:-3.11}"

# ── Identity ─────────────────────────────────────────────────────────────────
VERSION="${VERSION:-$(git -C "$DAEMON_REPO" describe --tags --always --dirty 2>/dev/null || echo "0.0.0")}"
GIT_SHA="$(git -C "$DAEMON_REPO" rev-parse --short HEAD)"
BUILT_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
ARCH="$(uname -m)"

ARCHIVE_NAME="kanooptorrentd-${VERSION}-${ARCH}.tgz"
STAGE="$(mktemp -d -t ktd-pkg.XXXXXX)"
trap 'rm -rf "$STAGE"' EXIT

echo "==> Workspace : $WORKSPACE"
echo "==> Build dir : $BUILD_DIR"
echo "==> Web repo  : $WEB_REPO"
echo "==> Stage     : $STAGE"
echo "==> Version   : $VERSION ($GIT_SHA)"
echo "==> Target    : linux/$ARCH"

mkdir -p "$STAGE"/{bin,lib,web/{backend,frontend/dist,wheels},systemd,hooks}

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
    ((copied_kanoop++))
done
[[ $copied_kanoop -gt 0 ]] || { echo "    ! No KanoopXxxQt .so found in $BUILD_DIR"; exit 1; }
echo "    + $copied_kanoop files"

# ── 3. Bundled third-party libs (Qt6, libtorrent, etc.) ──────────────────────
echo "==> [3/8] third-party libs (Qt, libtorrent, …)"
copied_third=0
while IFS= read -r line; do
    [[ "$line" =~ \=\>[[:space:]]+([^[:space:]]+) ]] || continue
    src="${BASH_REMATCH[1]}"
    [[ "$src" == "not" || -z "$src" ]] && continue
    [[ -e "$src" ]] || continue
    base="$(basename "$src")"
    # Only bundle the heavyweight non-system stuff. Anything matching libc,
    # libm, libdl, libpthread, etc. stays on the host where the dynamic
    # linker will find it.
    case "$base" in
        libQt6*|libtorrent-rasterbar*|libssl*|libcrypto*|libstdc++*|libgcc_s*|libicu*)
            real="$(readlink -f "$src")"
            cp "$real" "$STAGE/lib/$(basename "$real")"
            # Preserve the soname symlink the binary actually asks for.
            [[ "$base" != "$(basename "$real")" ]] && \
                ln -sf "$(basename "$real")" "$STAGE/lib/$base"
            ((copied_third++))
            ;;
    esac
done < <(ldd "$DAEMON_BIN")
echo "    + $copied_third files"

# ── 4. Frontend ──────────────────────────────────────────────────────────────
echo "==> [4/8] frontend (npm run build)"
( cd "$WEB_REPO/frontend" && npm run build > /dev/null )
cp -r "$WEB_REPO/frontend/dist/." "$STAGE/web/frontend/dist/"

# ── 5. FastAPI source + wheels ───────────────────────────────────────────────
echo "==> [5/8] FastAPI source"
cp -r "$WEB_REPO/backend/app" "$STAGE/web/backend/"
cp "$WEB_REPO/backend/requirements.txt" "$STAGE/web/backend/"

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

# ── 6. Systemd unit templates + hooks ────────────────────────────────────────
echo "==> [7/8] systemd templates + hooks"
cp "$PACKAGING/systemd"/*.template "$STAGE/systemd/"
cp "$PACKAGING/hooks"/*.sh "$STAGE/hooks/"
chmod +x "$STAGE/hooks"/*.sh

# ── 7. Manifest ──────────────────────────────────────────────────────────────
echo "==> [8/8] manifest + signature"
sed -e "s|@VERSION@|$VERSION|g" \
    -e "s|@GIT_SHA@|$GIT_SHA|g" \
    -e "s|@BUILT_AT@|$BUILT_AT|g" \
    -e "s|@ARCH@|$ARCH|g" \
    "$PACKAGING/manifest.json.template" > "$STAGE/manifest.json"

# Sanity-check JSON before signing.
python3 -m json.tool < "$STAGE/manifest.json" > /dev/null

# ── 8. Sign ──────────────────────────────────────────────────────────────────
[[ -f "$SIGNING_KEY" ]] || {
    echo "    ! Signing key not found at $SIGNING_KEY"
    echo "    ! Set KTD_SIGNING_KEY or generate one:"
    echo "    !   openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:4096 -out $SIGNING_KEY"
    exit 1
}
openssl dgst -sha256 -sign "$SIGNING_KEY" -out "$STAGE/manifest.json.sig" "$STAGE/manifest.json"

# ── Tar ──────────────────────────────────────────────────────────────────────
mkdir -p "$OUT_DIR"
( cd "$STAGE" && tar czf "$OUT_DIR/$ARCHIVE_NAME" . )

echo
echo "==> Done"
echo "    archive : $OUT_DIR/$ARCHIVE_NAME"
echo "    size    : $(du -h "$OUT_DIR/$ARCHIVE_NAME" | cut -f1)"
echo "    sha256  : $(sha256sum "$OUT_DIR/$ARCHIVE_NAME" | cut -d' ' -f1)"
