#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Assembles a standalone macOS UnboundFS.app bundle from the Swift release build
# (Universal arm64 + x86_64 by default), approved Shear brand assets, bundled
# unboundfs-inspect + unboundfs-privileged-mount.sh, and statically linked
# OpenMacFUSE + ntfs-3g 2026.11.30.

set -euo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "Error: package-app-bundle.sh targets macOS (Darwin) only." >&2
    exit 1
fi

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_BUNDLE="${1:-$REPO_ROOT/.build/UnboundFS.app}"
NTFS3G_STAGE="${2:-$REPO_ROOT/.build/openmacfuse-ntfs3g}"
VERSION="${UNBOUNDFS_VERSION:-0.1.0-alpha.1}"
UNIVERSAL="${UNIVERSAL:-1}"

ARCH_ARGS=()
if [[ "$UNIVERSAL" == "1" ]]; then
    ARCH_ARGS=(--arch arm64 --arch x86_64)
fi

echo "==> [1/5] Building release UnboundFS app and unboundfs-inspect CLI (UNIVERSAL=${UNIVERSAL})..."
swift build --package-path "$REPO_ROOT" -c release "${ARCH_ARGS[@]}" --product UnboundFS
swift build --package-path "$REPO_ROOT" -c release "${ARCH_ARGS[@]}" --product unboundfs-inspect
BIN_DIR="$(swift build --package-path "$REPO_ROOT" -c release "${ARCH_ARGS[@]}" --show-bin-path)"
APP_BIN="$BIN_DIR/UnboundFS"
INSPECT_BIN="$BIN_DIR/unboundfs-inspect"

if [[ ! -x "$APP_BIN" || ! -x "$INSPECT_BIN" ]]; then
    echo "FAIL: built release binaries missing in $BIN_DIR" >&2
    exit 1
fi

if [[ "$UNIVERSAL" == "1" ]]; then
    for bin in "$APP_BIN" "$INSPECT_BIN"; do
        info="$(lipo -info "$bin")"
        echo "    $info"
        if ! echo "$info" | grep -q "arm64" || ! echo "$info" | grep -q "x86_64"; then
            echo "FAIL: expected universal arm64 + x86_64 binary for $bin" >&2
            exit 1
        fi
    done
fi

echo "==> [2/5] Validating approved Shear AppIcon.icns with macOS iconutil..."
ICONSET_TMP="$(mktemp -d /tmp/unboundfs-iconutil-check.XXXXXX)/AppIcon.iconset"
iconutil -c iconset -o "$ICONSET_TMP" "$REPO_ROOT/design/brand/app-icon/AppIcon.icns"
ICON_COUNT="$(ls -1 "$ICONSET_TMP"/*.png | wc -l | tr -d ' ')"
echo "    iconutil extracted $ICON_COUNT PNG representations from AppIcon.icns"
rm -rf "$(dirname "$ICONSET_TMP")"
if [[ "$ICON_COUNT" -lt 8 ]]; then
    echo "FAIL: expected at least 8 icon representations in AppIcon.icns" >&2
    exit 1
fi

echo "==> [3/5] Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources/bin" "$APP_BUNDLE/Contents/Resources/licenses"

cp -f "$APP_BIN" "$APP_BUNDLE/Contents/MacOS/UnboundFS"
chmod +x "$APP_BUNDLE/Contents/MacOS/UnboundFS"

cp -f "$INSPECT_BIN" "$APP_BUNDLE/Contents/Resources/bin/unboundfs-inspect"
cp -f "$REPO_ROOT/scripts/unboundfs-privileged-mount.sh" "$APP_BUNDLE/Contents/Resources/bin/unboundfs-privileged-mount.sh"
cp -f "$REPO_ROOT/scripts/unboundfs-passwordless-setup.sh" "$APP_BUNDLE/Contents/Resources/bin/unboundfs-passwordless-setup.sh"
chmod +x \
    "$APP_BUNDLE/Contents/Resources/bin/unboundfs-inspect" \
    "$APP_BUNDLE/Contents/Resources/bin/unboundfs-privileged-mount.sh" \
    "$APP_BUNDLE/Contents/Resources/bin/unboundfs-passwordless-setup.sh"

# Preserve approved Shear visual assets byte-for-byte
cp -f "$REPO_ROOT/design/brand/app-icon/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
cp -f "$REPO_ROOT/design/brand/app-icon/png/AppIcon-default-1024.png" "$APP_BUNDLE/Contents/Resources/AppIcon-light.png"
cp -f "$REPO_ROOT/design/brand/app-icon/png/AppIcon-dark-1024.png" "$APP_BUNDLE/Contents/Resources/AppIcon-dark.png"

# Generate official Dark Shear .icns bundle icon from approved 1024px Dark Shear PNG
DARK_ICONSET_TMP="$(mktemp -d)/AppIcon-dark.iconset"
mkdir -p "$DARK_ICONSET_TMP"
DARK_SRC="$REPO_ROOT/design/brand/app-icon/png/AppIcon-dark-1024.png"
sips -z 16 16     "$DARK_SRC" --out "$DARK_ICONSET_TMP/icon_16x16.png" >/dev/null
sips -z 32 32     "$DARK_SRC" --out "$DARK_ICONSET_TMP/icon_16x16@2x.png" >/dev/null
sips -z 32 32     "$DARK_SRC" --out "$DARK_ICONSET_TMP/icon_32x32.png" >/dev/null
sips -z 64 64     "$DARK_SRC" --out "$DARK_ICONSET_TMP/icon_32x32@2x.png" >/dev/null
sips -z 128 128   "$DARK_SRC" --out "$DARK_ICONSET_TMP/icon_128x128.png" >/dev/null
sips -z 256 256   "$DARK_SRC" --out "$DARK_ICONSET_TMP/icon_128x128@2x.png" >/dev/null
sips -z 256 256   "$DARK_SRC" --out "$DARK_ICONSET_TMP/icon_256x256.png" >/dev/null
sips -z 512 512   "$DARK_SRC" --out "$DARK_ICONSET_TMP/icon_256x256@2x.png" >/dev/null
sips -z 512 512   "$DARK_SRC" --out "$DARK_ICONSET_TMP/icon_512x512.png" >/dev/null
cp -f "$DARK_SRC" "$DARK_ICONSET_TMP/icon_512x512@2x.png"
iconutil -c icns "$DARK_ICONSET_TMP" -o "$APP_BUNDLE/Contents/Resources/AppIcon-dark.icns"
rm -rf "$(dirname "$DARK_ICONSET_TMP")"

cp -f "$REPO_ROOT/design/brand/menubar/UnboundFSMenubarTemplate.png" "$APP_BUNDLE/Contents/Resources/UnboundFSMenubarTemplate.png"
cp -f "$REPO_ROOT/design/brand/menubar/UnboundFSMenubarTemplate@2x.png" "$APP_BUNDLE/Contents/Resources/UnboundFSMenubarTemplate@2x.png"
cp -f "$REPO_ROOT/LICENSE" "$APP_BUNDLE/Contents/Resources/licenses/UNBOUNDFS-GPL-2.0.txt"

if [[ -x "$NTFS3G_STAGE/bin/ntfs-3g" ]]; then
    cp -f "$NTFS3G_STAGE/bin/ntfs-3g" "$APP_BUNDLE/Contents/Resources/bin/ntfs-3g"
    chmod +x "$APP_BUNDLE/Contents/Resources/bin/ntfs-3g"
    if [[ -d "$NTFS3G_STAGE/licenses" ]]; then
        cp -f "$NTFS3G_STAGE/licenses/"* "$APP_BUNDLE/Contents/Resources/licenses/"
    fi
    echo "    Bundled OpenMacFUSE + ntfs-3g ($(lipo -archs "$APP_BUNDLE/Contents/Resources/bin/ntfs-3g")) and upstream licenses."
fi

cat > "$APP_BUNDLE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>UnboundFS</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>io.github.ish4ra.UnboundFS</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>UnboundFS</string>
    <key>CFBundleDisplayName</key>
    <string>UnboundFS</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © 2026 Ishara Lakshan. Licensed under GNU GPL v2.0 or later.</string>
</dict>
</plist>
EOF

echo "==> [4/5] Linting Info.plist..."
plutil -lint "$APP_BUNDLE/Contents/Info.plist"

echo "==> [5/5] Ad-hoc signing and verifying bundle..."
codesign --force --deep --sign - "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

echo "==> Packaged UnboundFS.app successfully at $APP_BUNDLE"
