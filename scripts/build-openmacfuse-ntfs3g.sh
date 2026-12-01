#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Reproducible macOS build script for UnboundFS:
#   - ntfstool/openmacfuse (MIT) pinned commit -> libopenmacfuse.a (universal arm64 + x86_64)
#   - tuxera/ntfs-3g (GPL-2.0-or-later) tag 2026.11.30 -> statically linked ntfs-3g
#
# Set UNIVERSAL=1 (default) to build a fat universal binary (arm64 + x86_64) that
# runs natively on both Apple Silicon and Intel Macs with zero external runtime dylibs.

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
UNIVERSAL="${UNIVERSAL:-1}"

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

echo "==> [2/4] Building OpenMacFUSE (UNIVERSAL=${UNIVERSAL})..."
if [[ "$RUN_UPSTREAM_TESTS" == "1" ]]; then
    echo "==> Running OpenMacFUSE upstream unit tests (native make test)..."
    make -C "$OPENMACFUSE_DIR" clean >/dev/null
    make -C "$OPENMACFUSE_DIR" MINVER=14.0 test
fi

make -C "$OPENMACFUSE_DIR" clean >/dev/null
if [[ "$UNIVERSAL" == "1" ]]; then
    make -C "$OPENMACFUSE_DIR" ARCHFLAGS="-arch arm64 -arch x86_64" MINVER=14.0 lib
    lipo -info "$OPENMACFUSE_DIR/build/libopenmacfuse.a"
else
    make -C "$OPENMACFUSE_DIR" MINVER=14.0 lib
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
popd >/dev/null

NCPU="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
HOST_ARCH="$(uname -m)"
BUILD_TRIPLE="${HOST_ARCH}-apple-darwin"
if [[ "$HOST_ARCH" == "arm64" ]]; then
    BUILD_TRIPLE="aarch64-apple-darwin"
fi

build_ntfs3g_slice() {
    local arch="$1"
    local host_triple="$2"
    local slice_dir="$WORK_DIR/ntfs3g-build-${arch}"

    echo "==> Building ntfs-3g slice for ${arch} (${host_triple})..."
    rm -rf "$slice_dir"
    mkdir -p "$slice_dir"
    pushd "$slice_dir" >/dev/null

    export PKG_CONFIG_PATH="$PKGCONFIG_DIR"
    "$NTFS3G_DIR/configure" \
        --build="$BUILD_TRIPLE" \
        --host="$host_triple" \
        --with-fuse=external \
        --disable-fuse3 \
        --disable-ntfsprogs \
        --disable-crypto \
        --disable-plugins \
        --disable-mount-helper \
        --disable-ldconfig \
        --enable-shared=no \
        --enable-static=yes \
        CC="clang" \
        CFLAGS="-O2 -arch ${arch} -mmacosx-version-min=14.0" \
        LDFLAGS="-arch ${arch} -mmacosx-version-min=14.0"

    make -C libntfs-3g -j"$NCPU"
    make -C src -j"$NCPU" ntfs-3g ntfs-3g.probe
    popd >/dev/null
}

if [[ "$UNIVERSAL" == "1" ]]; then
    build_ntfs3g_slice "arm64" "aarch64-apple-darwin"
    build_ntfs3g_slice "x86_64" "x86_64-apple-darwin"

    lipo -create \
        "$WORK_DIR/ntfs3g-build-arm64/src/ntfs-3g" \
        "$WORK_DIR/ntfs3g-build-x86_64/src/ntfs-3g" \
        -output "$OUT_DIR/bin/ntfs-3g"

    lipo -create \
        "$WORK_DIR/ntfs3g-build-arm64/src/ntfs-3g.probe" \
        "$WORK_DIR/ntfs3g-build-x86_64/src/ntfs-3g.probe" \
        -output "$OUT_DIR/bin/ntfs-3g.probe"

    echo "==> Verifying universal slices (lipo -info)..."
    LIPO_OUT="$(lipo -info "$OUT_DIR/bin/ntfs-3g")"
    echo "    $LIPO_OUT"
    if ! echo "$LIPO_OUT" | grep -q "arm64" || ! echo "$LIPO_OUT" | grep -q "x86_64"; then
        echo "FAIL: ntfs-3g is not a universal arm64 + x86_64 binary!" >&2
        exit 1
    fi
else
    if [[ "$HOST_ARCH" == "arm64" ]]; then
        build_ntfs3g_slice "arm64" "aarch64-apple-darwin"
        cp -f "$WORK_DIR/ntfs3g-build-arm64/src/ntfs-3g" "$OUT_DIR/bin/ntfs-3g"
        cp -f "$WORK_DIR/ntfs3g-build-arm64/src/ntfs-3g.probe" "$OUT_DIR/bin/ntfs-3g.probe"
    else
        build_ntfs3g_slice "x86_64" "x86_64-apple-darwin"
        cp -f "$WORK_DIR/ntfs3g-build-x86_64/src/ntfs-3g" "$OUT_DIR/bin/ntfs-3g"
        cp -f "$WORK_DIR/ntfs3g-build-x86_64/src/ntfs-3g.probe" "$OUT_DIR/bin/ntfs-3g.probe"
    fi
fi

chmod +x "$OUT_DIR/bin/ntfs-3g" "$OUT_DIR/bin/ntfs-3g.probe"

# Preserve upstream license and attribution notices alongside built binaries
cp -f "$OPENMACFUSE_DIR/LICENSE" "$OUT_DIR/licenses/OPENMACFUSE-LICENSE.txt"
if [[ -f "$OPENMACFUSE_DIR/NOTICE" ]]; then
    cp -f "$OPENMACFUSE_DIR/NOTICE" "$OUT_DIR/licenses/OPENMACFUSE-NOTICE.txt"
fi
cp -f "$NTFS3G_DIR/COPYING" "$OUT_DIR/licenses/NTFS3G-COPYING.txt"
if [[ -f "$NTFS3G_DIR/COPYING.LIB" ]]; then
    cp -f "$NTFS3G_DIR/COPYING.LIB" "$OUT_DIR/licenses/NTFS3G-COPYING.LIB.txt"
fi

verify_no_external_dylibs() {
    local arch_flag="$1"
    local out
    out="$(otool -arch "$arch_flag" -L "$OUT_DIR/bin/ntfs-3g")"
    echo "--- otool -arch $arch_flag -L ---"
    echo "$out"
    local non_sys
    non_sys="$(echo "$out" | tail -n +2 | awk '{print $1}' | grep -vE '^(/usr/lib/|/System/Library/)' || true)"
    if [[ -n "$non_sys" ]]; then
        echo "FAIL: ntfs-3g ($arch_flag) links non-system dynamic libraries:" >&2
        echo "$non_sys" >&2
        exit 1
    fi
}

echo "==> Verifying dynamic library dependencies (zero external dylibs)..."
if [[ "$UNIVERSAL" == "1" ]]; then
    verify_no_external_dylibs "arm64"
    verify_no_external_dylibs "x86_64"
else
    verify_no_external_dylibs "$HOST_ARCH"
fi

echo "==> Success! Built standalone OpenMacFUSE + ntfs-3g binary at:"
echo "    $OUT_DIR/bin/ntfs-3g"
