#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Reproducible macOS build script for UnboundFS Phase 2b:
#   - ntfstool/openmacfuse (MIT) pinned commit -> libopenmacfuse.a
#   - tuxera/ntfs-3g (GPL-2.0-or-later) tag 2026.11.30 -> statically linked ntfs-3g
#
# Requires only macOS Xcode Command Line Tools + autotools (autoconf, automake,
# libtool, pkg-config, libgcrypt for aclocal m4 macro). Produces a standalone
# binary with zero external FUSE or Homebrew runtime dylib dependencies.

set -euo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "Error: build-openmacfuse-ntfs3g.sh targets macOS (Darwin) only." >&2
    exit 1
fi

OPENMACFUSE_COMMIT="f3176af45881fbdc3fcb4de81769096806188d07"
NTFS3G_TAG="2026.11.30"

OUT_DIR="${1:-$(pwd)/.build/openmacfuse-ntfs3g}"
WORK_DIR="${2:-/tmp/unboundfs-build-openmacfuse-ntfs3g}"
RUN_UPSTREAM_TESTS="${RUN_UPSTREAM_TESTS:-1}"

mkdir -p "$OUT_DIR/bin" "$OUT_DIR/licenses" "$WORK_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"
WORK_DIR="$(cd "$WORK_DIR" && pwd)"

OPENMACFUSE_DIR="$WORK_DIR/openmacfuse"
NTFS3G_DIR="$WORK_DIR/ntfs-3g"
PKGCONFIG_DIR="$WORK_DIR/pkgconfig"
mkdir -p "$PKGCONFIG_DIR"

echo "==> [1/4] Fetching pinned OpenMacFUSE ($OPENMACFUSE_COMMIT)..."
if [[ ! -d "$OPENMACFUSE_DIR" ]]; then
    git clone --quiet https://github.com/ntfstool/openmacfuse.git "$OPENMACFUSE_DIR"
fi
git -C "$OPENMACFUSE_DIR" fetch --quiet origin "$OPENMACFUSE_COMMIT" || true
git -C "$OPENMACFUSE_DIR" checkout --quiet "$OPENMACFUSE_COMMIT"

echo "==> [2/4] Building OpenMacFUSE (libopenmacfuse.a)..."
make -C "$OPENMACFUSE_DIR" clean >/dev/null
make -C "$OPENMACFUSE_DIR" MINVER=14.0 lib
if [[ "$RUN_UPSTREAM_TESTS" == "1" ]]; then
    echo "==> Running OpenMacFUSE upstream unit tests (make test)..."
    make -C "$OPENMACFUSE_DIR" MINVER=14.0 test
fi

# Generate temporary pkg-config fuse.pc pointing directly to static libopenmacfuse.a
cat > "$PKGCONFIG_DIR/fuse.pc" <<EOF
prefix=${OPENMACFUSE_DIR}
exec_prefix=\${prefix}
libdir=\${prefix}/build
includedir=\${prefix}/include

Name: fuse
Description: OpenMacFUSE in-process NFSv4.0 FUSE 2.x library (MIT)
Version: 2.9.9
Libs: -L\${libdir} -lopenmacfuse -lpthread -framework CoreFoundation -framework IOKit
Cflags: -I\${includedir} -DFUSE_USE_VERSION=26
EOF

echo "==> [3/4] Fetching pinned tuxera/ntfs-3g ($NTFS3G_TAG)..."
if [[ ! -d "$NTFS3G_DIR" ]]; then
    git clone --quiet --depth 1 --branch "$NTFS3G_TAG" https://github.com/tuxera/ntfs-3g.git "$NTFS3G_DIR"
fi

echo "==> [4/4] Configuring and building statically linked ntfs-3g..."
pushd "$NTFS3G_DIR" >/dev/null

if command -v glibtoolize >/dev/null 2>&1; then
    export LIBTOOLIZE=glibtoolize
fi

# Include Homebrew aclocal search paths if present (needed for libgcrypt.m4 during autoreconf)
ACLOCAL_PATHS=""
for candidate in /opt/homebrew/share/aclocal /usr/local/share/aclocal; do
    if [[ -d "$candidate" ]]; then
        ACLOCAL_PATHS="${ACLOCAL_PATHS:+${ACLOCAL_PATHS}:}${candidate}"
    fi
done
if [[ -n "$ACLOCAL_PATHS" ]]; then
    export ACLOCAL_PATH="${ACLOCAL_PATHS}${ACLOCAL_PATH:+:${ACLOCAL_PATH}}"
fi

./autogen.sh

export PKG_CONFIG_PATH="$PKGCONFIG_DIR"
./configure \
    --with-fuse=external \
    --disable-fuse3 \
    --disable-ntfsprogs \
    --disable-crypto \
    --disable-plugins \
    --disable-mount-helper \
    --disable-ldconfig \
    --enable-shared=no \
    --enable-static=yes \
    CFLAGS="-O2 -mmacosx-version-min=14.0" \
    LDFLAGS="-mmacosx-version-min=14.0"

NCPU="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
make -C libntfs-3g -j"$NCPU"
# Build ONLY high-level FUSE 2.x `ntfs-3g` and `ntfs-3g.probe` (not lowntfs-3g)
make -C src -j"$NCPU" ntfs-3g ntfs-3g.probe

cp -f src/ntfs-3g "$OUT_DIR/bin/ntfs-3g"
cp -f src/ntfs-3g.probe "$OUT_DIR/bin/ntfs-3g.probe"
chmod +x "$OUT_DIR/bin/ntfs-3g" "$OUT_DIR/bin/ntfs-3g.probe"
popd >/dev/null

# Preserve upstream license and attribution notices alongside built binaries
cp -f "$OPENMACFUSE_DIR/LICENSE" "$OUT_DIR/licenses/OPENMACFUSE-LICENSE.txt"
if [[ -f "$OPENMACFUSE_DIR/NOTICE" ]]; then
    cp -f "$OPENMACFUSE_DIR/NOTICE" "$OUT_DIR/licenses/OPENMACFUSE-NOTICE.txt"
fi
cp -f "$NTFS3G_DIR/COPYING" "$OUT_DIR/licenses/NTFS3G-COPYING.txt"
if [[ -f "$NTFS3G_DIR/COPYING.LIB" ]]; then
    cp -f "$NTFS3G_DIR/COPYING.LIB" "$OUT_DIR/licenses/NTFS3G-COPYING.LIB.txt"
fi

echo "==> Verifying dynamic library dependencies (otool -L)..."
OTOOL_OUT="$(otool -L "$OUT_DIR/bin/ntfs-3g")"
echo "$OTOOL_OUT"

# Assert zero external/Homebrew/macFUSE runtime dylibs (only /usr/lib and /System/Library allowed)
NON_SYSTEM_LIBS="$(echo "$OTOOL_OUT" | tail -n +2 | awk '{print $1}' | grep -vE '^(/usr/lib/|/System/Library/)' || true)"
if [[ -n "$NON_SYSTEM_LIBS" ]]; then
    echo "FAIL: ntfs-3g links non-system dynamic libraries:" >&2
    echo "$NON_SYSTEM_LIBS" >&2
    exit 1
fi

echo "==> Success! Built standalone OpenMacFUSE + ntfs-3g binary at:"
echo "    $OUT_DIR/bin/ntfs-3g"
