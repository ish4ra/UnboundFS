#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Phase 2b live read-only mount test on macOS using a disposable NTFS disk image.
# Verifies:
#   1. BitLocker image is refused before invoking ntfs-3g.
#   2. Readable disposable NTFS image passes NTFSVolumeInspector.
#   3. OpenMacFUSE + ntfs-3g mounts the image strictly read-only (-o ro).
#   4. Known file content reads back accurately from the mounted volume.
#   5. Write attempts fail (EROFS / read-only filesystem).
#   6. Clean unmount succeeds and image SHA-256 is 100% unchanged.

set -euo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "Error: test-openmacfuse-ro-mount.sh targets macOS (Darwin) only." >&2
    exit 1
fi

SPIKE_BIN="${1:?Usage: $0 <unboundfs-mount-spike> <ntfs-3g-bin> <images-dir>}"
NTFS3G_BIN="${2:?Usage: $0 <unboundfs-mount-spike> <ntfs-3g-bin> <images-dir>}"
IMAGES_DIR="${3:?Usage: $0 <unboundfs-mount-spike> <ntfs-3g-bin> <images-dir>}"

READABLE_IMG="$IMAGES_DIR/readable-ro.img"
BITLOCKER_IMG="$IMAGES_DIR/bitlocker.img"

if [[ ! -f "$READABLE_IMG" ]]; then
    echo "FAIL: missing disposable image $READABLE_IMG" >&2
    exit 1
fi

MNT_DIR="$(mktemp -d /tmp/unboundfs-ro-mnt.XXXXXX)"
MOUNTED=0

cleanup() {
    if [[ "$MOUNTED" == "1" ]]; then
        /sbin/umount "$MNT_DIR" 2>/dev/null || /sbin/umount -f "$MNT_DIR" 2>/dev/null || true
        sleep 1
    fi
    rmdir "$MNT_DIR" 2>/dev/null || true
}
trap cleanup EXIT

echo "==> [1/5] Verifying BitLocker refusal guardrail via unboundfs-mount-spike..."
if [[ -f "$BITLOCKER_IMG" ]]; then
    set +e
    "$SPIKE_BIN" "$BITLOCKER_IMG" "$MNT_DIR" --ntfs3g "$NTFS3G_BIN" --dry-run
    BL_EXIT=$?
    set -e
    if [[ "$BL_EXIT" -ne 20 ]]; then
        echo "FAIL: expected exit 20 for BitLocker image, got $BL_EXIT" >&2
        exit 1
    fi
    echo "PASS: BitLocker image refused with exit 20."
fi

echo "==> [2/5] Recording SHA-256 of disposable image before read-only mount..."
BEFORE_HASH="$(shasum -a 256 "$READABLE_IMG" | awk '{print $1}')"
echo "    before: $BEFORE_HASH"

echo "==> [3/5] Mounting disposable NTFS image read-only via OpenMacFUSE + ntfs-3g..."
export OPENMACFUSE_LOG="/tmp/unboundfs-openmacfuse-spike.log"
rm -f "$OPENMACFUSE_LOG"

if ! "$SPIKE_BIN" "$READABLE_IMG" "$MNT_DIR" --ntfs3g "$NTFS3G_BIN"; then
    echo "FAIL: OpenMacFUSE read-only mount failed." >&2
    if [[ -f "$OPENMACFUSE_LOG" ]]; then
        echo "--- OPENMACFUSE_LOG ---" >&2
        cat "$OPENMACFUSE_LOG" >&2
    fi
    exit 1
fi
MOUNTED=1

echo "==> [4/5] Verifying mounted directory, file read-back, and read-only write rejection..."
mount | grep -F "$MNT_DIR" || true
ls -la "$MNT_DIR"

ACTUAL_TEXT="$(cat "$MNT_DIR/hello-unboundfs.txt")"
EXPECTED_TEXT="UnboundFS Phase 2b read-only verification"
if [[ "$ACTUAL_TEXT" != "$EXPECTED_TEXT" ]]; then
    echo "FAIL: read-back mismatch!" >&2
    echo "  expected: '$EXPECTED_TEXT'" >&2
    echo "  actual:   '$ACTUAL_TEXT'" >&2
    exit 1
fi
echo "PASS: Read back expected file content from NTFS image via OpenMacFUSE."

if touch "$MNT_DIR/must-not-write.txt" 2>/dev/null; then
    echo "FAIL: write unexpectedly succeeded on a read-only mount!" >&2
    exit 1
fi
echo "PASS: Write attempt rejected as expected on read-only mount."

echo "==> [5/5] Unmounting cleanly and verifying SHA-256 immutability..."
/sbin/umount "$MNT_DIR"
MOUNTED=0
sleep 1

AFTER_HASH="$(shasum -a 256 "$READABLE_IMG" | awk '{print $1}')"
echo "    after:  $AFTER_HASH"

if [[ "$BEFORE_HASH" != "$AFTER_HASH" ]]; then
    echo "FAIL: disposable NTFS image was modified during read-only mount!" >&2
    exit 1
fi

echo "PASS: OpenMacFUSE + ntfs-3g read-only mount, read-back, write-rejection, clean unmount, and SHA-256 immutability all succeeded on macOS!"
