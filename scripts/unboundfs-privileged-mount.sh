#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Privileged helper invoked via macOS native administrator authorization for
# physical external NTFS drives. Enforces strict validation:
#   - Rejects disk0 / internal system drives outright
#   - Always runs `unboundfs-inspect` (O_RDONLY) before unmounting or mounting R/W
#   - Never force-unmounts volumes with open files
#   - Uses windows_names + NFC normalization + OpenMacFUSE watchdog/guard

set -euo pipefail

ACTION="${1:-}"

validate_partition_bsd() {
    local bsd="$1"
    if [[ ! "$bsd" =~ ^disk[1-9][0-9]*s[1-9][0-9]*$ ]]; then
        echo "Refused invalid or internal partition identifier: $bsd" >&2
        exit 64
    fi
}

validate_whole_disk_bsd() {
    local bsd="$1"
    if [[ ! "$bsd" =~ ^disk[1-9][0-9]*$ ]]; then
        echo "Refused invalid or internal whole-disk identifier: $bsd" >&2
        exit 64
    fi
}

validate_mount_point() {
    local mnt="$1"
    if [[ "$mnt" != /Volumes/* ]]; then
        echo "Refused mount point outside /Volumes/: $mnt" >&2
        exit 64
    fi
    local name="${mnt#/Volumes/}"
    if [[ -z "$name" || "$name" == "." || "$name" == ".." || "$name" == */* ]]; then
        echo "Refused unsafe mount point path: $mnt" >&2
        exit 64
    fi
}

allocate_mount_point() {
    local base_name="$1"
    local uid="$2"
    local gid="$3"
    local candidate="/Volumes/${base_name}"
    local suffix=2

    while [[ -e "$candidate" ]]; do
        candidate="/Volumes/${base_name}-${suffix}"
        suffix=$((suffix + 1))
        if [[ "$suffix" -gt 99 ]]; then
            echo "Could not allocate a unique mount point under /Volumes/" >&2
            exit 70
        fi
    done

    mkdir -p "$candidate"
    chown "${uid}:${gid}" "$candidate"
    echo "$candidate"
}

case "$ACTION" in
    inspect)
        INSPECT_BIN="${2:?missing inspect binary}"
        BSD_NAME="${3:?missing partition BSD name}"
        validate_partition_bsd "$BSD_NAME"
        if [[ ! -x "$INSPECT_BIN" ]]; then
            echo "unboundfs-inspect binary not executable: $INSPECT_BIN" >&2
            exit 65
        fi
        set +e
        "$INSPECT_BIN" "/dev/r${BSD_NAME}" --json
        INSPECT_EXIT=$?
        set -e
        # Exit codes 0 (eligible), 10 (forcedReadOnly), 20 (refused) all return valid JSON
        if [[ "$INSPECT_EXIT" -ne 0 && "$INSPECT_EXIT" -ne 10 && "$INSPECT_EXIT" -ne 20 ]]; then
            exit "$INSPECT_EXIT"
        fi
        ;;

    mount-rw)
        INSPECT_BIN="${2:?missing inspect binary}"
        NTFS3G_BIN="${3:?missing ntfs-3g binary}"
        BSD_NAME="${4:?missing partition BSD name}"
        SAFE_VOLNAME="${5:?missing volume name}"
        MOUNT_UID="${6:?missing uid}"
        MOUNT_GID="${7:?missing gid}"

        validate_partition_bsd "$BSD_NAME"
        if [[ ! "$MOUNT_UID" =~ ^[0-9]+$ || ! "$MOUNT_GID" =~ ^[0-9]+$ ]]; then
            echo "Invalid numeric uid/gid" >&2
            exit 64
        fi
        if [[ ! -x "$INSPECT_BIN" || ! -x "$NTFS3G_BIN" ]]; then
            echo "Bundled inspect or ntfs-3g binary missing/not executable" >&2
            exit 65
        fi

        # 1. Mandatory strictly read-only safety inspection BEFORE unmounting or mounting
        set +e
        REPORT_JSON="$("$INSPECT_BIN" "/dev/r${BSD_NAME}" --json)"
        INSPECT_EXIT=$?
        set -e

        if [[ "$INSPECT_EXIT" -eq 10 || "$INSPECT_EXIT" -eq 20 ]]; then
            echo "UNBOUNDFS_RESULT=BLOCKED"
            echo "UNBOUNDFS_REPORT_JSON_BEGIN"
            printf '%s\n' "$REPORT_JSON"
            echo "UNBOUNDFS_REPORT_JSON_END"
            exit 0
        fi
        if [[ "$INSPECT_EXIT" -ne 0 ]]; then
            echo "Pre-mount safety inspector failed unexpectedly (exit $INSPECT_EXIT)" >&2
            exit "$INSPECT_EXIT"
        fi

        # 2. Safely unmount Apple's built-in read-only NTFS mount (never force!)
        if /sbin/mount | grep -q "^/dev/${BSD_NAME} "; then
            /usr/sbin/diskutil unmount "/dev/${BSD_NAME}" >/dev/null
        fi

        # 3. Allocate clean mount point under /Volumes/
        MOUNT_POINT="$(allocate_mount_point "$SAFE_VOLNAME" "$MOUNT_UID" "$MOUNT_GID")"

        # 4. Mount Read/Write via statically linked OpenMacFUSE + ntfs-3g 2026.11.30
        export OPENMACFUSE_WATCHDOG_S=30
        export OPENMACFUSE_GUARD=1
        export OPENMACFUSE_GUARD_S=20
        export OPENMACFUSE_LOG="/tmp/unboundfs-openmacfuse.log"
        touch "$OPENMACFUSE_LOG" && chmod 644 "$OPENMACFUSE_LOG" || true

        MOUNT_OPTS="rw,windows_names,noatime,uid=${MOUNT_UID},gid=${MOUNT_GID},openmacfuse_nfc=1,openmacfuse_case=insensitive,volname=${SAFE_VOLNAME}"
        if ! "$NTFS3G_BIN" -o "$MOUNT_OPTS" "/dev/r${BSD_NAME}" "$MOUNT_POINT"; then
            rmdir "$MOUNT_POINT" 2>/dev/null || true
            # Attempt to restore macOS read-only mount on failure
            /usr/sbin/diskutil mount readOnly "/dev/${BSD_NAME}" >/dev/null 2>&1 || true
            echo "OpenMacFUSE ntfs-3g failed to mount /dev/r${BSD_NAME}" >&2
            exit 71
        fi

        # Verify mount is active
        if ! /sbin/mount | grep -Fq " on ${MOUNT_POINT} "; then
            rmdir "$MOUNT_POINT" 2>/dev/null || true
            /usr/sbin/diskutil mount readOnly "/dev/${BSD_NAME}" >/dev/null 2>&1 || true
            echo "Mount point ${MOUNT_POINT} did not appear in mount table" >&2
            exit 72
        fi

        echo "UNBOUNDFS_RESULT=MOUNTED_RW"
        echo "UNBOUNDFS_MOUNT_POINT=${MOUNT_POINT}"
        echo "UNBOUNDFS_REPORT_JSON_BEGIN"
        printf '%s\n' "$REPORT_JSON"
        echo "UNBOUNDFS_REPORT_JSON_END"
        ;;

    unmount-and-ro)
        BSD_NAME="${2:?missing partition BSD name}"
        MOUNT_POINT="${3:?missing mount point}"
        validate_partition_bsd "$BSD_NAME"
        validate_mount_point "$MOUNT_POINT"

        /bin/sync
        if /sbin/mount | grep -Fq " on ${MOUNT_POINT} "; then
            /sbin/umount "$MOUNT_POINT"
        fi
        rmdir "$MOUNT_POINT" 2>/dev/null || true
        /usr/sbin/diskutil mount readOnly "/dev/${BSD_NAME}" >/dev/null
        ;;

    safe-eject)
        WHOLE_DISK="${2:?missing whole disk BSD name}"
        MOUNT_POINT="${3:?missing mount point}"
        validate_whole_disk_bsd "$WHOLE_DISK"
        validate_mount_point "$MOUNT_POINT"

        /bin/sync
        if /sbin/mount | grep -Fq " on ${MOUNT_POINT} "; then
            /sbin/umount "$MOUNT_POINT"
        fi
        rmdir "$MOUNT_POINT" 2>/dev/null || true
        /usr/sbin/diskutil eject "/dev/${WHOLE_DISK}" >/dev/null
        ;;

    *)
        echo "Usage: $0 <inspect|mount-rw|unmount-and-ro|safe-eject> ..." >&2
        exit 64
        ;;
esac
