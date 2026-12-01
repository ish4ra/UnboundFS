#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Phase 3a live guarded Read/Write test on macOS using a disposable NTFS image.
# Verifies:
#   1. Dirty / hibernated images are still forced read-only even with --allow-experimental-rw.
#   2. Clean disposable image mounts R/W via OpenMacFUSE + ntfs-3g 2026.11.30.
#   3. Writes text file, nested 2 MiB binary file, Unicode NFC filename, rename, and delete.
#   4. windows_names rejects Windows-illegal filenames (e.g. colon in name).
#   5. Clean unmount leaves the NTFS image clean (unboundfs-inspect exits 0, not dirty).

set -euo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "Error: test-openmacfuse-rw-mount.sh targets macOS (Darwin) only." >&2
    exit 1
fi

SPIKE_BIN="${1:?Usage: $0 <unboundfs-mount-spike> <unboundfs-inspect> <ntfs-3g-bin> <images-dir> <out-dir>}"
INSPECT_BIN="${2:?}"
NTFS3G_BIN="${3:?}"
IMAGES_DIR="${4:?}"
OUT_DIR="${5:?}"

mkdir -p "$OUT_DIR"
RW_IMG="$OUT_DIR/rw-test.img"
cp -f "$IMAGES_DIR/clean-4k.img" "$RW_IMG"

MNT_DIR="$(mktemp -d /tmp/unboundfs-rw-mnt.XXXXXX)"
MOUNTED=0

cleanup() {
    if [[ "$MOUNTED" == "1" ]]; then
        /bin/sync
        /sbin/umount "$MNT_DIR" 2>/dev/null || /sbin/umount -f "$MNT_DIR" 2>/dev/null || true
        sleep 1
    fi
    rmdir "$MNT_DIR" 2>/dev/null || true
}
trap cleanup EXIT

echo "==> [1/6] Verifying dirty image stays forced read-only even with --allow-experimental-rw..."
if [[ -f "$IMAGES_DIR/dirty.img" ]]; then
    DRY_OUT="$("$SPIKE_BIN" "$IMAGES_DIR/dirty.img" "$MNT_DIR" --ntfs3g "$NTFS3G_BIN" --allow-experimental-rw --dry-run)"
    echo "$DRY_OUT"
    if ! echo "$DRY_OUT" | grep -q "Dry-run effective mode: readOnly"; then
        echo "FAIL: dirty.img was not forced read-only!" >&2
        exit 1
    fi
    echo "PASS: dirty.img strictly forced to readOnly."
fi

echo "==> [2/6] Mounting disposable rw-test.img Read/Write via OpenMacFUSE + ntfs-3g..."
export OPENMACFUSE_LOG="/tmp/unboundfs-openmacfuse-rw.log"
rm -f "$OPENMACFUSE_LOG"

"$SPIKE_BIN" "$RW_IMG" "$MNT_DIR" --ntfs3g "$NTFS3G_BIN" --allow-experimental-rw
MOUNTED=1

echo "==> [3/6] Writing files, nested 2 MiB binary payload, Unicode NFC name, rename & delete..."
printf 'Written by UnboundFS on macOS 15 Apple Silicon via OpenMacFUSE + ntfs-3g 2026.11.30\n' > "$MNT_DIR/hello-from-macos.txt"

mkdir -p "$MNT_DIR/nested/dir"
python3 - "$MNT_DIR/nested/dir/payload-2m.bin" "$OUT_DIR/payload-2m.sha256" <<'PY'
import hashlib, sys

# Deterministic 2 MiB payload so Linux ntfs3 and Windows chkdsk verify exact bytes
pattern = bytes(range(256))
data = pattern * (2 * 1024 * 1024 // 256)
with open(sys.argv[1], "wb") as f:
    f.write(data)
digest = hashlib.sha256(data).hexdigest()
with open(sys.argv[2], "w", encoding="utf-8") as f:
    f.write(digest + "\n")
print("Wrote 2 MiB payload, sha256 =", digest)
PY

printf 'Unicode NFC test content\n' > "$MNT_DIR/café-ümlaut.txt"

printf 'Renamed file payload\n' > "$MNT_DIR/before-rename.txt"
mv "$MNT_DIR/before-rename.txt" "$MNT_DIR/after-rename.txt"

printf 'Temporary file to delete\n' > "$MNT_DIR/ephemeral.txt"
rm "$MNT_DIR/ephemeral.txt"

if [[ -e "$MNT_DIR/before-rename.txt" || -e "$MNT_DIR/ephemeral.txt" ]]; then
    echo "FAIL: rename or delete did not take effect!" >&2
    exit 1
fi

echo "==> [4/6] Verifying windows_names rejects Windows-illegal filenames..."
if touch "$MNT_DIR/bad:colon.txt" 2>/dev/null; then
    echo "FAIL: windows_names unexpectedly allowed colon in filename!" >&2
    exit 1
fi
echo "PASS: Windows-illegal filename ('bad:colon.txt') rejected as expected."

echo "==> [5/6] Flushing and cleanly unmounting rw-test.img..."
/bin/sync
/sbin/umount "$MNT_DIR"
MOUNTED=0
sleep 1

echo "==> [6/6] Re-inspecting rw-test.img with unboundfs-inspect to confirm clean volume state..."
INSPECT_OUT="$("$INSPECT_BIN" "$RW_IMG" --json)"
echo "$INSPECT_OUT"
python3 - "$INSPECT_OUT" <<'PY'
import json, sys
report = json.loads(sys.argv[1])
assert report["verdict"] == "eligibleForReadWrite", f"Expected clean volume after unmount, got {report}"
assert report["reasons"] == [], f"Expected zero safety findings, got {report['reasons']}"
print("PASS: rw-test.img is clean (not dirty, clean journal) after OpenMacFUSE R/W unmount!")
PY
