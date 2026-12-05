#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Creates a compressed, verified standalone macOS installer DMG for UnboundFS.app
# with an Applications drag-install symlink, concise Gatekeeper/safety install note,
# preserved GPL/MIT license notices, and a SHA-256 checksum file.

set -euo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "Error: create-dmg.sh targets macOS (Darwin) only." >&2
    exit 1
fi

APP_BUNDLE="${1:?Usage: $0 <path-to-UnboundFS.app> <output-dir> [version]}"
OUT_DIR="${2:?Usage: $0 <path-to-UnboundFS.app> <output-dir> [version]}"
VERSION="${3:-0.1.0-alpha.1}"

if [[ ! -d "$APP_BUNDLE" ]]; then
    echo "FAIL: app bundle not found at $APP_BUNDLE" >&2
    exit 1
fi

APP_ARCHS="$(lipo -archs "$APP_BUNDLE/Contents/MacOS/UnboundFS" 2>/dev/null || uname -m)"
if echo "$APP_ARCHS" | grep -q "arm64" && echo "$APP_ARCHS" | grep -q "x86_64"; then
    ARCH_LABEL="universal"
else
    ARCH_LABEL="$(uname -m)"
fi

mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"

DMG_NAME="UnboundFS-${VERSION}-macOS-${ARCH_LABEL}.dmg"
DMG_PATH="${OUT_DIR}/${DMG_NAME}"
SHA_PATH="${DMG_PATH}.sha256"

STAGE_DIR="$(mktemp -d /tmp/unboundfs-dmg-stage.XXXXXX)"
cleanup() {
    rm -rf "$STAGE_DIR"
}
trap cleanup EXIT

echo "==> [1/4] Staging DMG contents in $STAGE_DIR..."
cp -R "$APP_BUNDLE" "$STAGE_DIR/UnboundFS.app"
ln -s /Applications "$STAGE_DIR/Applications"

if [[ -d "$APP_BUNDLE/Contents/Resources/licenses" ]]; then
    mkdir -p "$STAGE_DIR/LICENSES"
    cp -f "$APP_BUNDLE/Contents/Resources/licenses/"* "$STAGE_DIR/LICENSES/"
fi

cat > "$STAGE_DIR/INSTALL.txt" <<EOF
UnboundFS ${VERSION} — Storage without boundaries.
==================================================

1. Drag UnboundFS.app into the Applications folder.

2. First Launch & One-Time Permissions on macOS 14/15:
   - Open UnboundFS from Applications.
   - If macOS Gatekeeper blocks the free unsigned build, open:
     System Settings -> Privacy & Security -> scroll down -> click "Open Anyway".
   - If macOS Sequoia says "UnboundFS is damaged", clear quarantine once in Terminal:
       xattr -cr /Applications/UnboundFS.app
   - Inside UnboundFS:
     a) Click "Lock App Identity & Relaunch (1-Time)" so updates keep Full Disk Access.
     b) Grant Full Disk Access: System Settings -> Privacy & Security -> Full Disk Access
        -> toggle UnboundFS ON -> Quit & Reopen.
     c) Optional: Enable "Passwordless Mode (1-Time)" for zero-password mounts/ejects.
   - UnboundFS appears as a monochrome Shear icon in your macOS menu bar.

3. Using an External Windows NTFS Drive:
   - Plug in your NTFS drive; macOS mounts it Read-Only by default.
   - Use the floating Shear HUD or menu bar icon -> "Enable Read/Write".
   - UnboundFS inspects the drive strictly read-only first (blocking Windows
     Fast Startup / hiberfil.sys, dirty volumes, unclean v2.0 journals, or BitLocker).
   - Always click "Eject" or "Disable R/W" in UnboundFS before unplugging the drive.

4. Safety & License:
   - Pre-release software: always keep backups of important data.
   - Licensed under GNU GPL v2.0 or later (GPL-2.0-or-later).
   - Bundled OpenMacFUSE (MIT) and ntfs-3g 2026.11.30 (GPL-2.0-or-later)
     notices are included in the LICENSES folder.
EOF

echo "==> [2/4] Creating compressed UDZO DMG at $DMG_PATH..."
rm -f "$DMG_PATH" "$SHA_PATH"
DMG_CREATED=0
for attempt in 1 2 3 4 5; do
    if hdiutil create \
        -volname "UnboundFS ${VERSION}" \
        -srcfolder "$STAGE_DIR" \
        -ov \
        -format UDZO \
        -imagekey zlib-level=9 \
        "$DMG_PATH"; then
        DMG_CREATED=1
        break
    fi
    echo "WARN: hdiutil create attempt ${attempt}/5 failed (transient macOS Resource busy); retrying in 3s..." >&2
    rm -f "$DMG_PATH"
    sleep 3
done
if [[ "$DMG_CREATED" -ne 1 ]]; then
    echo "FAIL: hdiutil create failed after 5 attempts." >&2
    exit 1
fi

echo "==> [3/4] Verifying DMG integrity (hdiutil verify)..."
hdiutil verify "$DMG_PATH"

echo "==> [4/4] Generating and verifying SHA-256 checksum..."
(
    cd "$OUT_DIR"
    shasum -a 256 "$DMG_NAME" > "$SHA_PATH"
    shasum -a 256 -c "$SHA_PATH"
)

ls -lh "$DMG_PATH" "$SHA_PATH"
echo "==> Success! Created verified DMG: $DMG_PATH"
