#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Disposable NTFS disk-image integration tests for `unboundfs-inspect`.
# Never touches physical block devices; operates strictly on temporary files.

set -euo pipefail

INSPECT_BIN="${1:?Usage: $0 <path-to-unboundfs-inspect> <images-dir> [generate|verify]}"
IMAGES_DIR="${2:?Usage: $0 <path-to-unboundfs-inspect> <images-dir> [generate|verify]}"
MODE="${3:-generate}"

mkdir -p "$IMAGES_DIR"

sha256_file() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    else
        shasum -a 256 "$1" | awk '{print $1}'
    fi
}

assert_inspect() {
    local image="$1"
    local expected_exit="$2"
    local expected_verdict="$3"
    local expected_reason="${4:-}"
    local expected_cluster="${5:-}"

    local before_hash after_hash output actual_exit
    before_hash="$(sha256_file "$image")"

    set +e
    output="$("$INSPECT_BIN" "$image" --json)"
    actual_exit=$?
    set -e

    after_hash="$(sha256_file "$image")"

    if [[ "$before_hash" != "$after_hash" ]]; then
        echo "FAIL: $image SHA-256 changed during read-only inspection!"
        echo "  before: $before_hash"
        echo "  after:  $after_hash"
        exit 1
    fi

    if [[ "$actual_exit" -ne "$expected_exit" ]]; then
        echo "FAIL: $image exit code $actual_exit != expected $expected_exit"
        echo "$output"
        exit 1
    fi

    python3 - "$output" "$expected_verdict" "$expected_reason" "$expected_cluster" "$image" <<'PY'
import json, sys

raw, expected_verdict, expected_reason, expected_cluster, image = sys.argv[1:6]
report = json.loads(raw)

assert report["verdict"] == expected_verdict, f"{image}: verdict {report['verdict']} != {expected_verdict}"
assert report["defaultMountPolicy"]["requestedMode"] == "readOnly", f"{image}: defaultMountPolicy must be readOnly"

if expected_reason:
    codes = [r["code"] for r in report.get("reasons", [])]
    assert expected_reason in codes, f"{image}: expected reason {expected_reason} not in {codes}"
else:
    assert report.get("reasons", []) == [], f"{image}: expected no reasons, got {report.get('reasons')}"

if expected_cluster:
    actual_cluster = report["metadata"]["clusterSize"]
    assert actual_cluster == int(expected_cluster), f"{image}: clusterSize {actual_cluster} != {expected_cluster}"

print(f"PASS: {image} -> verdict={report['verdict']} exit_ok sha256_unchanged")
PY
}

if [[ "$MODE" == "generate" ]]; then
    echo "Generating disposable NTFS images with mkntfs in $IMAGES_DIR ..."

    # 1. Clean 4 KiB cluster NTFS image
    truncate -s 16M "$IMAGES_DIR/clean-4k.img"
    mkntfs -F -Q -c 4096 -L "UBFS_4K" "$IMAGES_DIR/clean-4k.img" >/dev/null

    # 2. Clean 64 KiB cluster NTFS image
    truncate -s 32M "$IMAGES_DIR/clean-64k.img"
    mkntfs -F -Q -c 65536 -L "UBFS_64K" "$IMAGES_DIR/clean-64k.img" >/dev/null

    # 3. Mutated BitLocker OEM ID copy
    cp "$IMAGES_DIR/clean-4k.img" "$IMAGES_DIR/bitlocker.img"
    python3 - "$IMAGES_DIR/bitlocker.img" <<'PY'
import sys
with open(sys.argv[1], "r+b") as f:
    f.seek(3)
    f.write(b"-FVE-FS-")
PY

    # 4. Mutated dirty $Volume copy (sets VOLUME_IS_DIRTY 0x0001 in real MFT record 3 with valid USA fixups)
    cp "$IMAGES_DIR/clean-4k.img" "$IMAGES_DIR/dirty.img"
    python3 - "$IMAGES_DIR/dirty.img" <<'PY'
import struct, sys

with open(sys.argv[1], "r+b") as f:
    boot = f.read(512)
    bps = struct.unpack_from("<H", boot, 0x0B)[0]
    spc = boot[0x0D]
    cluster_size = bps * spc
    mft_lcn = struct.unpack_from("<Q", boot, 0x30)[0]
    raw_rec = struct.unpack_from("<b", boot, 0x40)[0]
    rec_size = (1 << (-raw_rec)) if raw_rec < 0 else raw_rec * cluster_size

    rec3_off = mft_lcn * cluster_size + 3 * rec_size
    f.seek(rec3_off)
    rec = bytearray(f.read(rec_size))
    assert rec[0:4] == b"FILE"

    usa_off, usa_cnt = struct.unpack_from("<HH", rec, 4)
    # Restore USA fixups
    for s in range(rec_size // 512):
        end = (s + 1) * 512
        rec[end - 2:end] = rec[usa_off + (s + 1) * 2:usa_off + (s + 2) * 2]

    cursor = struct.unpack_from("<H", rec, 0x14)[0]
    found = False
    while cursor + 16 <= rec_size:
        atype = struct.unpack_from("<I", rec, cursor)[0]
        if atype == 0xFFFFFFFF:
            break
        alen = struct.unpack_from("<I", rec, cursor + 4)[0]
        if atype == 0x70 and rec[cursor + 8] == 0:
            voff = struct.unpack_from("<H", rec, cursor + 20)[0]
            flags = struct.unpack_from("<H", rec, cursor + voff + 10)[0]
            struct.pack_into("<H", rec, cursor + voff + 10, flags | 0x0001)
            found = True
            break
        cursor += alen
    assert found, "Could not locate $VOLUME_INFORMATION in MFT record 3"

    # Re-apply USA fixups
    usn = struct.unpack_from("<H", rec, usa_off)[0]
    for s in range(rec_size // 512):
        end = (s + 1) * 512
        rec[usa_off + (s + 1) * 2:usa_off + (s + 2) * 2] = rec[end - 2:end]
        struct.pack_into("<H", rec, end - 2, usn)

    f.seek(rec3_off)
    f.write(rec)
PY

    # 5. Real active hiberfil.sys copy (written via loop-mounted ntfs3/ntfs-3g or ntfscp fallback)
    cp "$IMAGES_DIR/clean-4k.img" "$IMAGES_DIR/hiberfil.img"
    HIBER_TMP="$(mktemp)"
    python3 - "$HIBER_TMP" <<'PY'
import sys
with open(sys.argv[1], "wb") as f:
    f.write(b"hibr" + b"\x00" * 8188)
PY

    MNT_DIR="$(mktemp -d)"
    if sudo mount -t ntfs3 -o loop "$IMAGES_DIR/hiberfil.img" "$MNT_DIR" 2>/dev/null; then
        sudo cp "$HIBER_TMP" "$MNT_DIR/hiberfil.sys"
        sync
        sudo umount "$MNT_DIR"
    elif sudo ntfs-3g "$IMAGES_DIR/hiberfil.img" "$MNT_DIR" 2>/dev/null; then
        sudo cp "$HIBER_TMP" "$MNT_DIR/hiberfil.sys"
        sync
        sudo umount "$MNT_DIR"
    else
        echo "FAIL: unable to populate hiberfil.sys on disposable NTFS image"
        rm -rf "$MNT_DIR" "$HIBER_TMP"
        exit 1
    fi
    rm -rf "$MNT_DIR" "$HIBER_TMP"

    # 6. Clean readable NTFS image containing a known file for Phase 2b macOS OpenMacFUSE read-only mount spike
    cp "$IMAGES_DIR/clean-4k.img" "$IMAGES_DIR/readable-ro.img"
    HELLO_TMP="$(mktemp)"
    printf 'UnboundFS Phase 2b read-only verification\n' > "$HELLO_TMP"
    MNT_DIR="$(mktemp -d)"
    if sudo mount -t ntfs3 -o loop "$IMAGES_DIR/readable-ro.img" "$MNT_DIR" 2>/dev/null; then
        sudo cp "$HELLO_TMP" "$MNT_DIR/hello-unboundfs.txt"
        sync
        sudo umount "$MNT_DIR"
    elif sudo ntfs-3g "$IMAGES_DIR/readable-ro.img" "$MNT_DIR" 2>/dev/null; then
        sudo cp "$HELLO_TMP" "$MNT_DIR/hello-unboundfs.txt"
        sync
        sudo umount "$MNT_DIR"
    else
        echo "FAIL: unable to populate hello-unboundfs.txt on readable-ro.img"
        rm -rf "$MNT_DIR" "$HELLO_TMP"
        exit 1
    fi
    rm -rf "$MNT_DIR" "$HELLO_TMP"
fi

echo "Running unboundfs-inspect verification suite ..."
assert_inspect "$IMAGES_DIR/clean-4k.img" 0 "eligibleForReadWrite" "" "4096"
assert_inspect "$IMAGES_DIR/clean-64k.img" 0 "eligibleForReadWrite" "" "65536"
assert_inspect "$IMAGES_DIR/readable-ro.img" 0 "eligibleForReadWrite" "" "4096"
assert_inspect "$IMAGES_DIR/bitlocker.img" 20 "refused" "bitLockerEncrypted" ""
assert_inspect "$IMAGES_DIR/dirty.img" 10 "forcedReadOnly" "dirtyVolume" "4096"
assert_inspect "$IMAGES_DIR/hiberfil.img" 10 "forcedReadOnly" "windowsHibernated" "4096"

echo "All disposable NTFS image integration checks passed."
