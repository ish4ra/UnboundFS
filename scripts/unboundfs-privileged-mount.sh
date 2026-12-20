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

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
INSTALLED_HELPER_DIR="/usr/local/libexec/unboundfs"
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

validate_volume_name() {
    local name="$1"
    local pattern='^[A-Za-z0-9._ -]+$'
    if [[ -z "$name" || "${#name}" -gt 64 || "$name" == "." || "$name" == ".." ]]; then
        echo "Refused invalid volume name: $name" >&2
        exit 64
    fi
    if [[ ! "$name" =~ $pattern ]]; then
        echo "Refused unsafe characters in volume name: $name" >&2
        exit 64
    fi
}

validate_uid_gid() {
    local req_uid="$1"
    local req_gid="$2"
    if [[ ! "$req_uid" =~ ^[0-9]+$ || ! "$req_gid" =~ ^[0-9]+$ ]]; then
        echo "Invalid numeric uid/gid" >&2
        exit 64
    fi
    if [[ "$req_uid" -eq 0 ]]; then
        echo "Refused root uid=0 mount ownership" >&2
        exit 64
    fi
    if [[ -n "${SUDO_UID:-}" && "$req_uid" != "${SUDO_UID}" ]]; then
        echo "Refused mismatched uid under sudo (expected ${SUDO_UID}, got ${req_uid})" >&2
        exit 64
    fi
    if [[ -n "${SUDO_GID:-}" && "$req_gid" != "${SUDO_GID}" ]]; then
        echo "Refused mismatched gid under sudo (expected ${SUDO_GID}, got ${req_gid})" >&2
        exit 64
    fi
}

resolve_inspect_bin() {
    local requested="$1"
    if [[ "$SCRIPT_DIR" == "$INSTALLED_HELPER_DIR" ]]; then
        printf '%s' "${INSTALLED_HELPER_DIR}/unboundfs-inspect"
    else
        printf '%s' "$requested"
    fi
}

resolve_ntfs3g_bin() {
    local requested="$1"
    if [[ "$SCRIPT_DIR" == "$INSTALLED_HELPER_DIR" ]]; then
        printf '%s' "${INSTALLED_HELPER_DIR}/ntfs-3g"
    else
        printf '%s' "$requested"
    fi
}

MANAGED_MOUNTS_TAB="/var/tmp/unboundfs-managed-mounts.tab"

record_managed_mount() {
    local bsd="$1"
    local mnt="$2"
    local tmp_tab="${MANAGED_MOUNTS_TAB}.tmp.$$"
    if [[ -f "$MANAGED_MOUNTS_TAB" ]]; then
        awk -F'|' -v mnt="$mnt" '$2 != mnt' "$MANAGED_MOUNTS_TAB" > "$tmp_tab" 2>/dev/null || true
    else
        : > "$tmp_tab"
    fi
    printf '%s|%s\n' "$bsd" "$mnt" >> "$tmp_tab"
    mv -f "$tmp_tab" "$MANAGED_MOUNTS_TAB"
    chmod 644 "$MANAGED_MOUNTS_TAB" 2>/dev/null || true
}

forget_managed_mount() {
    local mnt="$1"
    if [[ ! -f "$MANAGED_MOUNTS_TAB" ]]; then
        return 0
    fi
    local tmp_tab="${MANAGED_MOUNTS_TAB}.tmp.$$"
    awk -F'|' -v mnt="$mnt" '$2 != mnt' "$MANAGED_MOUNTS_TAB" > "$tmp_tab" 2>/dev/null || true
    mv -f "$tmp_tab" "$MANAGED_MOUNTS_TAB"
    chmod 644 "$MANAGED_MOUNTS_TAB" 2>/dev/null || true
}

reclaim_orphaned_mount_point() {
    local candidate="$1"
    if [[ ! -e "$candidate" ]]; then
        return 0
    fi

    # Case 1: Leftover empty directory not in /sbin/mount -> safe rmdir so we reuse /Volumes/<name>
    if ! /sbin/mount | grep -Fq " on ${candidate} ("; then
        if [[ -d "$candidate" ]]; then
            rmdir "$candidate" 2>/dev/null || true
        fi
        forget_managed_mount "$candidate"
        return 0
    fi

    # Case 2: OpenMacFUSE ntfs-3g process exists for this exact mount point, but its /dev/diskNsM disappeared
    local stale_dev
    stale_dev="$(/bin/ps -axo args | awk -v suffix=" ${candidate}" '
        index($0, "ntfs-3g") > 0 && index($0, "openmacfuse_") > 0 {
            sub(/[[:space:]]+$/, "")
            if (length($0) >= length(suffix) && substr($0, length($0) - length(suffix) + 1) == suffix) {
                for (i = 1; i <= NF; i++) {
                    if ($i ~ /^\/dev\/r?disk[1-9][0-9]*s[1-9][0-9]*$/) {
                        print $i
                        exit
                    }
                }
            }
        }' || true)"
    if [[ -n "$stale_dev" ]]; then
        local stale_bsd="${stale_dev#/dev/r}"
        stale_bsd="${stale_bsd#/dev/}"
        if [[ ! -e "/dev/${stale_bsd}" ]]; then
            /sbin/umount -f "$candidate" >/dev/null 2>&1 || true
            rmdir "$candidate" 2>/dev/null || true
            forget_managed_mount "$candidate"
        fi
        return 0
    fi

    # Case 3: Dead 127.0.0.1:/ loopback NFS mount whose ntfs-3g / FUSE server process already exited
    # (e.g., watchdog terminated after USB yank) -> zero server processes reference this exact mount point.
    if /sbin/mount | grep -E "^(127\.0\.0\.1|localhost):/.* on " | grep -Fq " on ${candidate} (nfs,"; then
        if ! /bin/ps -axo args | awk -v suffix=" ${candidate}" '
            index($0, "unboundfs-privileged-mount.sh") == 0 {
                sub(/[[:space:]]+$/, "")
                if (length($0) >= length(suffix) && substr($0, length($0) - length(suffix) + 1) == suffix) {
                    found = 1
                    exit 0
                }
            }
            END { exit(found ? 0 : 1) }'; then
            /sbin/umount -f "$candidate" >/dev/null 2>&1 || true
            rmdir "$candidate" 2>/dev/null || true
            forget_managed_mount "$candidate"
        fi
    fi
}

cleanup_all_orphans() {
    # 1. Check all mount points explicitly recorded by UnboundFS
    if [[ -f "$MANAGED_MOUNTS_TAB" ]]; then
        local line bsd mnt
        while IFS='|' read -r bsd mnt; do
            [[ -z "$mnt" ]] && continue
            if [[ "$mnt" != /Volumes/* ]]; then
                continue
            fi
            if [[ ! -e "/dev/${bsd}" ]] || ! /bin/ps -axo args | awk -v suffix=" ${mnt}" '
                index($0, "ntfs-3g") > 0 && index($0, "openmacfuse_") > 0 {
                    sub(/[[:space:]]+$/, "")
                    if (length($0) >= length(suffix) && substr($0, length($0) - length(suffix) + 1) == suffix) {
                        found = 1
                        exit 0
                    }
                }
                END { exit(found ? 0 : 1) }'; then
                if /sbin/mount | grep -Fq " on ${mnt} (nfs,"; then
                    /sbin/umount -f "$mnt" >/dev/null 2>&1 || true
                fi
                if [[ -d "$mnt" ]] && ! /sbin/mount | grep -Fq " on ${mnt} ("; then
                    rmdir "$mnt" 2>/dev/null || true
                fi
                forget_managed_mount "$mnt"
            fi
        done < "$MANAGED_MOUNTS_TAB"
    fi

    # 2. Sweep any dead 127.0.0.1:/ loopback NFS mounts under /Volumes/ with zero owning processes
    local mount_line mnt_path
    while IFS= read -r mount_line; do
        [[ -z "$mount_line" ]] && continue
        mnt_path="$(printf '%s' "$mount_line" | sed -n 's/^.* on \(\/Volumes\/[^()]*\) (nfs,.*/\1/p')"
        [[ -z "$mnt_path" ]] && continue
        reclaim_orphaned_mount_point "$mnt_path"
    done < <(/sbin/mount | grep -E '^(127\.0\.0\.1|localhost):/.* on /Volumes/.* \(nfs,' || true)
}

allocate_mount_point() {
    local base_name="$1"
    local uid="$2"
    local gid="$3"
    local candidate="/Volumes/${base_name}"
    local suffix=2

    cleanup_all_orphans
    reclaim_orphaned_mount_point "$candidate"

    while [[ -e "$candidate" ]]; do
        candidate="/Volumes/${base_name}-${suffix}"
        reclaim_orphaned_mount_point "$candidate"
        if [[ ! -e "$candidate" ]]; then
            break
        fi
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
    version)
        echo "UNBOUNDFS_HELPER_OK"
        ;;

    inspect)
        INSPECT_BIN="$(resolve_inspect_bin "${2:?missing inspect binary}")"
        BSD_NAME="${3:?missing partition BSD name}"
        validate_partition_bsd "$BSD_NAME"
        if [[ ! -x "$INSPECT_BIN" ]]; then
            echo "unboundfs-inspect binary not executable: $INSPECT_BIN" >&2
            exit 65
        fi
        set +e
        REPORT_JSON="$("$INSPECT_BIN" "/dev/r${BSD_NAME}" --json)"
        INSPECT_EXIT=$?
        set -e

        # On macOS, /dev/rdiskNsM can return EBUSY (16) while Apple's built-in NTFS driver
        # holds the partition mounted. Safely unmount (never force!), inspect strictly
        # O_RDONLY, and immediately restore Apple's Read-Only mount.
        if [[ "$INSPECT_EXIT" -eq 20 ]] && printf '%s' "$REPORT_JSON" | grep -q '"deviceBusy"'; then
            if /sbin/mount | grep -q "^/dev/${BSD_NAME} "; then
                if /usr/sbin/diskutil unmount "/dev/${BSD_NAME}" >/dev/null 2>&1; then
                    set +e
                    REPORT_JSON="$("$INSPECT_BIN" "/dev/r${BSD_NAME}" --json)"
                    INSPECT_EXIT=$?
                    set -e
                    /usr/sbin/diskutil mount readOnly "/dev/${BSD_NAME}" >/dev/null 2>&1 || true
                fi
            fi
        fi

        printf '%s\n' "$REPORT_JSON"
        # Exit codes 0 (eligible), 10 (forcedReadOnly), 20 (refused) all return valid JSON
        if [[ "$INSPECT_EXIT" -ne 0 && "$INSPECT_EXIT" -ne 10 && "$INSPECT_EXIT" -ne 20 ]]; then
            exit "$INSPECT_EXIT"
        fi
        ;;

    mount-rw|mount-rw-recover)
        INSPECT_BIN="$(resolve_inspect_bin "${2:?missing inspect binary}")"
        NTFS3G_BIN="$(resolve_ntfs3g_bin "${3:?missing ntfs-3g binary}")"
        BSD_NAME="${4:?missing partition BSD name}"
        SAFE_VOLNAME="${5:?missing volume name}"
        MOUNT_UID="${6:?missing uid}"
        MOUNT_GID="${7:?missing gid}"

        validate_partition_bsd "$BSD_NAME"
        validate_volume_name "$SAFE_VOLNAME"
        validate_uid_gid "$MOUNT_UID" "$MOUNT_GID"
        if [[ ! -x "$INSPECT_BIN" || ! -x "$NTFS3G_BIN" ]]; then
            echo "Bundled inspect or ntfs-3g binary missing/not executable" >&2
            exit 65
        fi

        INSPECT_EXTRA_ARGS=()
        NTFS3G_RECOVER_OPT=""
        if [[ "$ACTION" == "mount-rw-recover" ]]; then
            INSPECT_EXTRA_ARGS+=(--allow-recoverable-v1-journal)
            NTFS3G_RECOVER_OPT="recover,"
        fi

        # 1. Mandatory strictly read-only safety inspection BEFORE mounting Read/Write
        UNMOUNTED_FOR_INSPECT=0
        set +e
        REPORT_JSON="$("$INSPECT_BIN" "/dev/r${BSD_NAME}" --json ${INSPECT_EXTRA_ARGS[@]+"${INSPECT_EXTRA_ARGS[@]}"})"
        INSPECT_EXIT=$?
        set -e

        # If /dev/rdiskNsM is EBUSY while Apple's built-in NTFS driver holds the partition
        # mounted, safely unmount (never force!) to run the strictly O_RDONLY safety check.
        # If the safety gate blocks writes, restore macOS Read-Only immediately.
        if [[ "$INSPECT_EXIT" -eq 20 ]] && printf '%s' "$REPORT_JSON" | grep -q '"deviceBusy"'; then
            if /sbin/mount | grep -q "^/dev/${BSD_NAME} "; then
                if /usr/sbin/diskutil unmount "/dev/${BSD_NAME}" >/dev/null 2>&1; then
                    UNMOUNTED_FOR_INSPECT=1
                    set +e
                    REPORT_JSON="$("$INSPECT_BIN" "/dev/r${BSD_NAME}" --json ${INSPECT_EXTRA_ARGS[@]+"${INSPECT_EXTRA_ARGS[@]}"})"
                    INSPECT_EXIT=$?
                    set -e
                fi
            fi
        fi

        if [[ "$INSPECT_EXIT" -eq 10 || "$INSPECT_EXIT" -eq 20 ]]; then
            if [[ "$UNMOUNTED_FOR_INSPECT" -eq 1 ]]; then
                /usr/sbin/diskutil mount readOnly "/dev/${BSD_NAME}" >/dev/null 2>&1 || true
            fi
            echo "UNBOUNDFS_RESULT=BLOCKED"
            echo "UNBOUNDFS_REPORT_JSON_BEGIN"
            printf '%s\n' "$REPORT_JSON"
            echo "UNBOUNDFS_REPORT_JSON_END"
            exit 0
        fi
        if [[ "$INSPECT_EXIT" -ne 0 ]]; then
            if [[ "$UNMOUNTED_FOR_INSPECT" -eq 1 ]]; then
                /usr/sbin/diskutil mount readOnly "/dev/${BSD_NAME}" >/dev/null 2>&1 || true
            fi
            echo "Pre-mount safety inspector failed unexpectedly (exit $INSPECT_EXIT)" >&2
            exit "$INSPECT_EXIT"
        fi

        # 2. Safely unmount Apple's built-in read-only NTFS mount if still mounted (never force!)
        if /sbin/mount | grep -q "^/dev/${BSD_NAME} "; then
            /usr/sbin/diskutil unmount "/dev/${BSD_NAME}" >/dev/null
        fi

        # 3. Allocate clean mount point under /Volumes/
        MOUNT_POINT="$(allocate_mount_point "$SAFE_VOLNAME" "$MOUNT_UID" "$MOUNT_GID")"

        # 4. Mount Read/Write via statically linked OpenMacFUSE + ntfs-3g 2026.11.30
        # Note: ntfs-3g's unix_io expects the macOS block device (/dev/diskNsM, S_ISBLK),
        # whereas raw character devices (/dev/rdiskNsM, S_IFCHR) reject unaligned I/O.
        export OPENMACFUSE_WATCHDOG_S=30
        export OPENMACFUSE_GUARD=1
        export OPENMACFUSE_GUARD_S=20
        export OPENMACFUSE_LOG="/tmp/unboundfs-openmacfuse.log"
        touch "$OPENMACFUSE_LOG" && chmod 644 "$OPENMACFUSE_LOG" || true

        # Mount with `nobrowse` so macOS Finder does not show the internal `127.0.0.1`
        # loopback NFSv4.0 server in the Locations sidebar; UnboundFS displays the active
        # drive cleanly on the user's Desktop with a native external-drive icon instead.
        MOUNT_OPTS="rw,nobrowse,${NTFS3G_RECOVER_OPT}windows_names,noatime,uid=${MOUNT_UID},gid=${MOUNT_GID},openmacfuse_nfc=1,openmacfuse_case=insensitive,volname=${SAFE_VOLNAME}"
        if ! NTFS3G_ERR="$("$NTFS3G_BIN" -o "$MOUNT_OPTS" "/dev/${BSD_NAME}" "$MOUNT_POINT" 2>&1)"; then
            rmdir "$MOUNT_POINT" 2>/dev/null || true
            # Attempt to restore macOS read-only mount on failure
            /usr/sbin/diskutil mount readOnly "/dev/${BSD_NAME}" >/dev/null 2>&1 || true
            echo "OpenMacFUSE ntfs-3g failed to mount /dev/${BSD_NAME}: ${NTFS3G_ERR}" >&2
            exit 71
        fi

        # Verify mount is active
        if ! /sbin/mount | grep -Fq " on ${MOUNT_POINT} "; then
            rmdir "$MOUNT_POINT" 2>/dev/null || true
            /usr/sbin/diskutil mount readOnly "/dev/${BSD_NAME}" >/dev/null 2>&1 || true
            echo "Mount point ${MOUNT_POINT} did not appear in mount table" >&2
            exit 72
        fi

        record_managed_mount "$BSD_NAME" "$MOUNT_POINT"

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
        forget_managed_mount "$MOUNT_POINT"
        /usr/sbin/diskutil mount readOnly "/dev/${BSD_NAME}" >/dev/null
        ;;

    safe-eject)
        WHOLE_DISK="${2:?missing whole disk BSD name}"
        MOUNT_POINT="${3:?missing mount point}"
        validate_whole_disk_bsd "$WHOLE_DISK"
        validate_mount_point "$MOUNT_POINT"

        /bin/sync
        if /sbin/mount | grep -Fq " on ${MOUNT_POINT} "; then
            if [[ -e "/dev/${WHOLE_DISK}" ]]; then
                /sbin/umount "$MOUNT_POINT"
            else
                /sbin/umount -f "$MOUNT_POINT" >/dev/null 2>&1 || true
            fi
        fi
        rmdir "$MOUNT_POINT" 2>/dev/null || true
        forget_managed_mount "$MOUNT_POINT"
        if [[ -e "/dev/${WHOLE_DISK}" ]]; then
            /usr/sbin/diskutil eject "/dev/${WHOLE_DISK}" >/dev/null
        fi
        ;;

    cleanup-stale)
        BSD_NAME="${2:?missing partition BSD name}"
        MOUNT_POINT="${3:?missing mount point}"
        validate_partition_bsd "$BSD_NAME"
        validate_mount_point "$MOUNT_POINT"

        # Strictly refuse to touch any device that is still physically attached!
        if [[ -e "/dev/${BSD_NAME}" ]]; then
            echo "Refused cleanup-stale: /dev/${BSD_NAME} is still attached" >&2
            exit 64
        fi
        if /sbin/mount | grep -Fq " on ${MOUNT_POINT} "; then
            /sbin/umount -f "$MOUNT_POINT" >/dev/null 2>&1 || true
        fi
        rmdir "$MOUNT_POINT" 2>/dev/null || true
        forget_managed_mount "$MOUNT_POINT"
        ;;

    cleanup-orphans)
        cleanup_all_orphans
        ;;

    *)
        echo "Usage: $0 <version|inspect|mount-rw|mount-rw-recover|unmount-and-ro|safe-eject|cleanup-stale|cleanup-orphans> ..." >&2
        exit 64
        ;;
esac
