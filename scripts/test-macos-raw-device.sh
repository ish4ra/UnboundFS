#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Live macOS raw character (/dev/rdisk*) & block (/dev/disk*) device test.
# Uses `hdiutil attach -imagekey diskimage-class=CRawDiskImage -nomount` on
# disposable NTFS images to prove:
#   1. CRawDiskIO ioctl (DKIOCGETBLOCKCOUNT + DKIOCGETBLOCKSIZE) resolves true device size
#      (not fstat st_size == 0) on both /dev/rdisk* and /dev/disk*.
#   2. Sector-aligned pread handles unaligned 4-byte hiberfil.sys signature reads on /dev/rdisk*.
#   3. OpenMacFUSE + ntfs-3g 2026.11.30 mounts a real macOS /dev/rdisk* Read/Write,
#      writes and reads back a file, cleanly unmounts, and leaves the volume clean.

set -euo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "Error: test-macos-raw-device.sh targets macOS (Darwin) only." >&2
    exit 1
fi

INSPECT_BIN="${1:?Usage: $0 <unboundfs-inspect> <ntfs-3g-bin> <images-dir>}"
NTFS3G_BIN="${2:?}"
IMAGES_DIR="${3:?}"

WORK_DIR="$(mktemp -d /tmp/unboundfs-rawdev.XXXXXX)"
MNT_DIR="$WORK_DIR/mnt"
mkdir -p "$MNT_DIR"

CLEAN_COPY="$WORK_DIR/clean-raw.img"
HIBER_COPY="$WORK_DIR/hiber-raw.img"
cp -f "$IMAGES_DIR/clean-4k.img" "$CLEAN_COPY"
cp -f "$IMAGES_DIR/hiberfil.img" "$HIBER_COPY"

CLEAN_DEV=""
HIBER_DEV=""
MOUNTED=0

cleanup() {
    if [[ "$MOUNTED" == "1" ]]; then
        /bin/sync
        sudo /sbin/umount "$MNT_DIR" 2>/dev/null || sudo /sbin/umount -f "$MNT_DIR" 2>/dev/null || true
        sleep 1
    fi
    if [[ -n "$CLEAN_DEV" ]]; then
        hdiutil detach "$CLEAN_DEV" -force >/dev/null 2>&1 || true
    fi
    if [[ -n "$HIBER_DEV" ]]; then
        hdiutil detach "$HIBER_DEV" -force >/dev/null 2>&1 || true
    fi
    rm -rf "$WORK_DIR"
}
trap cleanup EXIT

INSPECT_OUT_FILE="$WORK_DIR/inspect.json"

run_inspect_checked() {
    local dev_path="$1"
    local expected_exit="$2"
    local attempt=1
    local rc=0

    while [[ "$attempt" -le 3 ]]; do
        set +e
        sudo "$INSPECT_BIN" "$dev_path" --json > "$INSPECT_OUT_FILE" 2>&1
        rc=$?
        set -e
        if [[ "$rc" -eq "$expected_exit" ]]; then
            return 0
        fi
        # Allow transient diskarbitrationd probe busy immediately after hdiutil attach
        if [[ "$rc" -eq 20 ]] && grep -q '"deviceBusy"' "$INSPECT_OUT_FILE"; then
            sleep 1
            attempt=$((attempt + 1))
            continue
        fi
        break
    done

    local compact_out
    compact_out="$(tr '\n' ' ' < "$INSPECT_OUT_FILE" | cut -c1-800)"
    echo "::error::unboundfs-inspect failed on ${dev_path}: exit=${rc} (expected ${expected_exit}) output=${compact_out}"
    cat "$INSPECT_OUT_FILE" >&2
    return 1
}

echo "==> [1/4] Attaching disposable clean-4k.img as a real macOS raw device via hdiutil..."
HDI_OUT="$(hdiutil attach -imagekey diskimage-class=CRawDiskImage -nomount "$CLEAN_COPY")"
echo "$HDI_OUT"
CLEAN_DEV="$(printf '%s\n' "$HDI_OUT" | awk 'NR==1 {print $1}')"
CLEAN_RDEV="/dev/r${CLEAN_DEV#/dev/}"
echo "    Attached block=$CLEAN_DEV raw=$CLEAN_RDEV"

echo "==> [2/4] Verifying unboundfs-inspect on real macOS $CLEAN_RDEV and $CLEAN_DEV..."
for DEV_PATH in "$CLEAN_RDEV" "$CLEAN_DEV"; do
    run_inspect_checked "$DEV_PATH" 0
    cat "$INSPECT_OUT_FILE"
    python3 - "$INSPECT_OUT_FILE" "$DEV_PATH" <<'PY'
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as f:
    report = json.load(f)
dev = sys.argv[2]
assert report["imageSizeBytes"] == 16 * 1024 * 1024, f"{dev}: expected 16 MiB, got {report['imageSizeBytes']}"
assert report["verdict"] == "eligibleForReadWrite", f"{dev}: expected eligibleForReadWrite, got {report}"
assert report["reasons"] == [], f"{dev}: expected zero reasons, got {report['reasons']}"
print(f"PASS: {dev} geometry ({report['imageSizeBytes']} B) + safety inspection succeeded!")
PY
done

echo "==> [3/4] Verifying unaligned 4-byte hiberfil.sys read on real macOS /dev/rdisk*..."
HIBER_DEV="$(hdiutil attach -imagekey diskimage-class=CRawDiskImage -nomount "$HIBER_COPY" | awk 'NR==1 {print $1}')"
HIBER_RDEV="/dev/r${HIBER_DEV#/dev/}"
echo "    Attached hiberfil raw=$HIBER_RDEV"

run_inspect_checked "$HIBER_RDEV" 10
cat "$INSPECT_OUT_FILE"
python3 - "$INSPECT_OUT_FILE" <<'PY'
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as f:
    report = json.load(f)
assert report["imageSizeBytes"] == 16 * 1024 * 1024, f"Expected 16 MiB, got {report['imageSizeBytes']}"
assert report["verdict"] == "forcedReadOnly", f"Expected forcedReadOnly, got {report}"
codes = [r["code"] for r in report["reasons"]]
assert "windowsHibernated" in codes, f"Expected windowsHibernated in {codes}"
print("PASS: Real /dev/rdisk* sector-aligned pread detected active hiberfil.sys!")
PY

hdiutil detach "$HIBER_DEV" >/dev/null
HIBER_DEV=""

echo "==> [4/4] Verifying live OpenMacFUSE + ntfs-3g Read/Write mount on real $CLEAN_DEV..."
export OPENMACFUSE_LOG="/tmp/unboundfs-openmacfuse-rawdev.log"
rm -f "$OPENMACFUSE_LOG"

MOUNT_UID="$(id -u)"
MOUNT_GID="$(id -g)"
MOUNT_OPTS="rw,windows_names,noatime,uid=${MOUNT_UID},gid=${MOUNT_GID},openmacfuse_nfc=1,openmacfuse_case=insensitive,volname=UBFS_RAWDEV"
NTFS3G_ERR_FILE="$WORK_DIR/ntfs3g.err"

if ! sudo "$NTFS3G_BIN" -o "$MOUNT_OPTS" "$CLEAN_DEV" "$MNT_DIR" >"$NTFS3G_ERR_FILE" 2>&1; then
    COMPACT_ERR="$(tr '\n' ' ' < "$NTFS3G_ERR_FILE" | cut -c1-800)"
    echo "::error::ntfs-3g failed to mount ${CLEAN_DEV} at ${MNT_DIR}: ${COMPACT_ERR}"
    cat "$NTFS3G_ERR_FILE" >&2
    if [[ -f "$OPENMACFUSE_LOG" ]]; then
        cat "$OPENMACFUSE_LOG" >&2
    fi
    exit 1
fi
MOUNTED=1

printf 'Verified on real macOS /dev/disk*!\n' > "$MNT_DIR/rawdev-check.txt"
ACTUAL="$(cat "$MNT_DIR/rawdev-check.txt")"
if [[ "$ACTUAL" != "Verified on real macOS /dev/disk*!" ]]; then
    echo "::error::read-back mismatch on ${CLEAN_DEV}: ${ACTUAL}"
    exit 1
fi

/bin/sync
sudo /sbin/umount "$MNT_DIR"
MOUNTED=0
sleep 1

run_inspect_checked "$CLEAN_RDEV" 0
cat "$INSPECT_OUT_FILE"
python3 - "$INSPECT_OUT_FILE" <<'PY'
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as f:
    report = json.load(f)
assert report["verdict"] == "eligibleForReadWrite", f"Post-unmount volume not clean: {report}"
assert report["reasons"] == [], f"Unexpected post-unmount reasons: {report['reasons']}"
print("PASS: Real /dev/disk* R/W mount, write/read-back, clean unmount, and /dev/rdisk* post-unmount inspection succeeded!")
PY
