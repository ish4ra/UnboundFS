#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
#
# One-time administrator setup/removal script for UnboundFS Passwordless Mode.
# This script is NEVER listed in /etc/sudoers.d/ and always requires macOS native
# administrator authorization when installing or uninstalling.
#
# What `install` creates:
#   1. /usr/local/libexec/unboundfs/ (root:wheel 0755) containing root-locked copies
#      of unboundfs-privileged-mount.sh, unboundfs-inspect, ntfs-3g, and helper.fingerprint
#   2. /etc/sudoers.d/unboundfs (root:wheel 0440, validated via `visudo -cf`) granting
#      NOPASSWD exclusively for `/usr/local/libexec/unboundfs/unboundfs-privileged-mount.sh`
#      to the invoking user.

set -euo pipefail

ACTION="${1:-}"
INSTALL_DIR="/usr/local/libexec/unboundfs"
SUDOERS_FILE="/etc/sudoers.d/unboundfs"

if [[ "$(id -u)" -ne 0 ]]; then
    echo "unboundfs-passwordless-setup.sh must run as root." >&2
    exit 1
fi

case "$ACTION" in
    install)
        BUNDLE_BIN_DIR="${2:?missing bundle bin dir}"
        TARGET_USER="${3:?missing target username}"
        HELPER_SCHEMA_VERSION="${4:?missing helper schema version}"

        if [[ ! "$TARGET_USER" =~ ^[A-Za-z0-9._-]+$ ]]; then
            echo "Refused invalid username: $TARGET_USER" >&2
            exit 64
        fi
        if ! id -u "$TARGET_USER" >/dev/null 2>&1; then
            echo "Target user does not exist: $TARGET_USER" >&2
            exit 64
        fi
        if [[ ! "$HELPER_SCHEMA_VERSION" =~ ^[A-Za-z0-9._-]{1,64}$ ]]; then
            echo "Refused invalid helper schema version" >&2
            exit 64
        fi

        SRC_SCRIPT="${BUNDLE_BIN_DIR}/unboundfs-privileged-mount.sh"
        SRC_INSPECT="${BUNDLE_BIN_DIR}/unboundfs-inspect"
        SRC_NTFS3G="${BUNDLE_BIN_DIR}/ntfs-3g"

        for f in "$SRC_SCRIPT" "$SRC_INSPECT" "$SRC_NTFS3G"; do
            if [[ ! -x "$f" ]]; then
                echo "Missing executable helper in app bundle: $f" >&2
                exit 65
            fi
        done

        # 1. Install root-owned, non-writable-by-user helper copies under /usr/local/libexec/unboundfs
        mkdir -p "$INSTALL_DIR"
        chown root:wheel "$INSTALL_DIR"
        chmod 0755 "$INSTALL_DIR"

        /usr/bin/install -o root -g wheel -m 0755 "$SRC_SCRIPT" "${INSTALL_DIR}/unboundfs-privileged-mount.sh"
        /usr/bin/install -o root -g wheel -m 0755 "$SRC_INSPECT" "${INSTALL_DIR}/unboundfs-inspect"
        /usr/bin/install -o root -g wheel -m 0755 "$SRC_NTFS3G" "${INSTALL_DIR}/ntfs-3g"

        TMP_VER="$(mktemp /tmp/unboundfs-ver.XXXXXX)"
        printf '%s\n' "$HELPER_SCHEMA_VERSION" > "$TMP_VER"
        /usr/bin/install -o root -g wheel -m 0644 "$TMP_VER" "${INSTALL_DIR}/helper.version"
        rm -f "$TMP_VER" "$INSTALL_DIR/helper.fingerprint"

        # 2. Generate and strictly validate /etc/sudoers.d/unboundfs with visudo
        TMP_SUDOERS="$(mktemp /tmp/unboundfs-sudoers.XXXXXX)"
        trap 'rm -f "$TMP_SUDOERS"' EXIT

        cat > "$TMP_SUDOERS" <<EOF
# Managed by UnboundFS — remove anytime via UnboundFS Settings -> Remove Passwordless Mode
Defaults!${INSTALL_DIR}/unboundfs-privileged-mount.sh !requiretty
${TARGET_USER} ALL=(root) NOPASSWD: ${INSTALL_DIR}/unboundfs-privileged-mount.sh
EOF
        chmod 0440 "$TMP_SUDOERS"

        if ! /usr/sbin/visudo -cf "$TMP_SUDOERS" >/dev/null 2>&1; then
            echo "visudo syntax check failed for generated sudoers rule" >&2
            exit 70
        fi

        mkdir -p /etc/sudoers.d
        chown root:wheel /etc/sudoers.d
        chmod 0750 /etc/sudoers.d

        /usr/bin/install -o root -g wheel -m 0440 "$TMP_SUDOERS" "$SUDOERS_FILE"
        rm -f "$TMP_SUDOERS"
        trap - EXIT

        if ! /usr/sbin/visudo -c >/dev/null 2>&1; then
            rm -f "$SUDOERS_FILE"
            echo "Global visudo check failed after install; rolled back $SUDOERS_FILE" >&2
            exit 70
        fi

        echo "UNBOUNDFS_PASSWORDLESS=INSTALLED"
        ;;

    uninstall)
        rm -f "$SUDOERS_FILE"
        rm -rf "$INSTALL_DIR"
        echo "UNBOUNDFS_PASSWORDLESS=UNINSTALLED"
        ;;

    *)
        echo "Usage: $0 <install <bundle_bin_dir> <username> <sha256>|uninstall>" >&2
        exit 64
        ;;
esac
