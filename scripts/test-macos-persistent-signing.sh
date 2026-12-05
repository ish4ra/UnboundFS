#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Live macOS 15 end-to-end verification of PersistentCodeSigner's exact workflow:
#   1. Generates a self-signed Code Signing cert using Apple's /usr/bin/openssl
#   2. Imports it into an isolated temporary macOS Keychain via /usr/bin/security
#   3. Signs nested binaries then outer UnboundFS.app with stable designated requirement
#   4. Verifies `codesign --verify --deep --strict` and confirms NO `cdhash` in DR
#   5. Simulates a subsequent app update (mutating bundle content), re-signs with
#      the same certificate, and proves the Designated Requirement is byte-identical!

set -euo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "Error: test-macos-persistent-signing.sh targets macOS only." >&2
    exit 1
fi

APP_SRC="${1:?Usage: $0 <path-to-UnboundFS.app>}"
if [[ ! -d "$APP_SRC" ]]; then
    echo "Error: app bundle not found at $APP_SRC" >&2
    exit 1
fi

WORK_DIR="$(mktemp -d /tmp/unboundfs-persign-ci.XXXXXX)"
KC_PATH="$WORK_DIR/test-signing.keychain-db"
KC_PASS="ci-test-keychain-pass"
COMMON_NAME="UnboundFS Local Signing"
BUNDLE_ID="io.github.ish4ra.UnboundFS"
ORIG_KEYCHAINS=()

while IFS= read -r line; do
    cleaned="$(printf '%s' "$line" | sed 's/^[[:space:]]*"//; s/"[[:space:]]*$//')"
    if [[ -n "$cleaned" ]]; then
        ORIG_KEYCHAINS+=("$cleaned")
    fi
done < <(/usr/bin/security list-keychains -d user)

cleanup() {
    if [[ "${#ORIG_KEYCHAINS[@]}" -gt 0 ]]; then
        /usr/bin/security list-keychains -d user -s "${ORIG_KEYCHAINS[@]}" >/dev/null 2>&1 || true
    fi
    /usr/bin/security delete-keychain "$KC_PATH" >/dev/null 2>&1 || true
    rm -rf "$WORK_DIR"
}
trap cleanup EXIT

run_checked() {
    local label="$1"
    shift
    local out_file="$WORK_DIR/step.out"
    set +e
    "$@" >"$out_file" 2>&1
    local rc=$?
    set -e
    if [[ "$rc" -ne 0 ]]; then
        local compact
        compact="$(tr '\n' ' ' < "$out_file" | cut -c1-800)"
        echo "::error::[${label}] failed (rc=${rc}): ${compact}"
        cat "$out_file" >&2
        exit "$rc"
    fi
    cat "$out_file"
}

sign_app_bundle() {
    local app_dir="$1"
    local sha1_upper="$2"
    local req="$3"

    # Sign nested Mach-O helper binaries first without overriding their own identifiers
    for helper in "$app_dir/Contents/Resources/bin/unboundfs-inspect" "$app_dir/Contents/Resources/bin/ntfs-3g"; do
        if [[ -f "$helper" ]]; then
            run_checked "codesign helper $(basename "$helper")" \
                /usr/bin/codesign --force --sign "$sha1_upper" --keychain "$KC_PATH" "$helper"
        fi
    done

    # Sign the outer app bundle with explicit stable designated requirement (zero cdhash)
    run_checked "codesign app $(basename "$app_dir")" \
        /usr/bin/codesign --force --sign "$sha1_upper" --keychain "$KC_PATH" --requirements "$req" "$app_dir"

    run_checked "codesign verify $(basename "$app_dir")" \
        /usr/bin/codesign --verify --deep --strict "$app_dir"
}

echo "==> [1/5] Creating isolated temporary macOS keychain..."
run_checked "create-keychain" /usr/bin/security create-keychain -p "$KC_PASS" "$KC_PATH"
run_checked "set-keychain-settings" /usr/bin/security set-keychain-settings -lut 3600 "$KC_PATH"
run_checked "unlock-keychain" /usr/bin/security unlock-keychain -p "$KC_PASS" "$KC_PATH"
run_checked "list-keychains" /usr/bin/security list-keychains -d user -s "$KC_PATH" ${ORIG_KEYCHAINS[@]+"${ORIG_KEYCHAINS[@]}"}

echo "==> [2/5] Generating self-signed Code Signing cert via /usr/bin/openssl..."
cat > "$WORK_DIR/openssl.cnf" <<EOF
[req]
distinguished_name = req_dn
x509_extensions = v3_codesign
prompt = no

[req_dn]
CN = ${COMMON_NAME}

[v3_codesign]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF

run_checked "openssl req" /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout "$WORK_DIR/key.pem" \
    -out "$WORK_DIR/cert.pem" \
    -days 7300 \
    -sha256 \
    -config "$WORK_DIR/openssl.cnf"

SHA1_UPPER="$(/usr/bin/openssl x509 -in "$WORK_DIR/cert.pem" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g' | tr '[:lower:]' '[:upper:]')"
SHA1_LOWER="$(printf '%s' "$SHA1_UPPER" | tr '[:upper:]' '[:lower:]')"
echo "    Cert SHA-1: $SHA1_LOWER"

run_checked "openssl pkcs12" /usr/bin/openssl pkcs12 -export \
    -inkey "$WORK_DIR/key.pem" \
    -in "$WORK_DIR/cert.pem" \
    -out "$WORK_DIR/identity.p12" \
    -passout "pass:p12secret" \
    -name "$COMMON_NAME"

run_checked "security import" /usr/bin/security import "$WORK_DIR/identity.p12" \
    -k "$KC_PATH" \
    -P "p12secret" \
    -T /usr/bin/codesign \
    -T /usr/bin/security \
    -A

run_checked "set-key-partition-list" /usr/bin/security set-key-partition-list \
    -S apple-tool:,apple:,codesign: -s -k "$KC_PASS" "$KC_PATH"

run_checked "find-identity" /usr/bin/security find-identity -p codesigning "$KC_PATH"

echo "==> [3/5] Signing v1 copy of UnboundFS.app with stable designated requirement..."
APP_V1="$WORK_DIR/UnboundFS-v1.app"
/usr/bin/ditto "$APP_SRC" "$APP_V1"
REQ="=designated => identifier \"${BUNDLE_ID}\" and certificate leaf = H\"${SHA1_LOWER}\""

sign_app_bundle "$APP_V1" "$SHA1_UPPER" "$REQ"

DR_V1="$(/usr/bin/codesign -d -r - "$APP_V1" 2>&1 | grep '^designated =>')"
echo "    v1 DR: $DR_V1"

if printf '%s' "$DR_V1" | grep -q "cdhash"; then
    echo "::error::Designated requirement unexpectedly contains cdhash: $DR_V1"
    exit 1
fi
if ! printf '%s' "$DR_V1" | grep -Fq "certificate leaf = H\"${SHA1_LOWER}\""; then
    echo "::error::Designated requirement missing expected certificate leaf hash: $DR_V1"
    exit 1
fi

echo "==> [4/5] Simulating v2 app update and re-signing with the same local cert..."
APP_V2="$WORK_DIR/UnboundFS-v2.app"
/usr/bin/ditto "$APP_SRC" "$APP_V2"
printf 'simulated-v2-release\n' > "$APP_V2/Contents/Resources/update-marker.txt"

sign_app_bundle "$APP_V2" "$SHA1_UPPER" "$REQ"

DR_V2="$(/usr/bin/codesign -d -r - "$APP_V2" 2>&1 | grep '^designated =>')"
echo "    v2 DR: $DR_V2"

echo "==> [5/6] Verifying byte-identical Designated Requirement across v1 -> v2 update..."
if [[ "$DR_V1" != "$DR_V2" ]]; then
    echo "::error::Designated requirement drifted across update! v1=[$DR_V1] vs v2=[$DR_V2]"
    exit 1
fi

echo "==> [6/6] Verifying Light/Dark icon assets & NSWorkspace.setIcon preserve codesign..."
test -f "$APP_V2/Contents/Resources/AppIcon-light.png"
test -f "$APP_V2/Contents/Resources/AppIcon-dark.png"
UNBOUNDFS_TEST_APP="$APP_V2" /usr/bin/swift -e '
import AppKit
import Foundation
guard let appPath = ProcessInfo.processInfo.environment["UNBOUNDFS_TEST_APP"] else { exit(1) }
let iconPath = appPath + "/Contents/Resources/AppIcon-dark.png"
guard let img = NSImage(contentsOfFile: iconPath) else { exit(2) }
guard NSWorkspace.shared.setIcon(img, forFile: appPath, options: []) else { exit(3) }
'
run_checked "codesign verify after dark icon apply" \
    /usr/bin/codesign --verify --deep --strict "$APP_V2"

DR_V2_AFTER_DARK="$(/usr/bin/codesign -d -r - "$APP_V2" 2>&1 | grep '^designated =>')"
if [[ "$DR_V2_AFTER_DARK" != "$DR_V1" ]]; then
    echo "::error::Designated requirement drifted after dark icon apply! [$DR_V2_AFTER_DARK]"
    exit 1
fi

UNBOUNDFS_TEST_APP="$APP_V2" /usr/bin/swift -e '
import AppKit
import Foundation
guard let appPath = ProcessInfo.processInfo.environment["UNBOUNDFS_TEST_APP"] else { exit(1) }
guard NSWorkspace.shared.setIcon(nil, forFile: appPath, options: []) else { exit(4) }
'
run_checked "codesign verify after light icon restore" \
    /usr/bin/codesign --verify --deep --strict "$APP_V2"

echo "PASS: Persistent local code signing & Light/Dark custom app icon round-trip verified on macOS 15 — DR is byte-identical (zero cdhash)!"
