#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Live macOS 15 end-to-end verification of PersistentCodeSigner's exact workflow:
#   1. Generates a self-signed Code Signing cert using Apple's /usr/bin/openssl
#   2. Imports it into an isolated temporary macOS Keychain via /usr/bin/security
#   3. Signs a copy of UnboundFS.app with explicit stable designated requirement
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

cleanup() {
    /usr/bin/security delete-keychain "$KC_PATH" >/dev/null 2>&1 || true
    rm -rf "$WORK_DIR"
}
trap cleanup EXIT

echo "==> [1/5] Creating isolated temporary macOS keychain..."
/usr/bin/security create-keychain -p "$KC_PASS" "$KC_PATH"
/usr/bin/security set-keychain-settings -lut 3600 "$KC_PATH"
/usr/bin/security unlock-keychain -p "$KC_PASS" "$KC_PATH"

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

/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout "$WORK_DIR/key.pem" \
    -out "$WORK_DIR/cert.pem" \
    -days 7300 \
    -sha256 \
    -config "$WORK_DIR/openssl.cnf"

SHA1_UPPER="$(/usr/bin/openssl x509 -in "$WORK_DIR/cert.pem" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g' | tr '[:lower:]' '[:upper:]')"
SHA1_LOWER="$(printf '%s' "$SHA1_UPPER" | tr '[:upper:]' '[:lower:]')"
echo "    Cert SHA-1: $SHA1_LOWER"

/usr/bin/openssl pkcs12 -export \
    -inkey "$WORK_DIR/key.pem" \
    -in "$WORK_DIR/cert.pem" \
    -out "$WORK_DIR/identity.p12" \
    -passout "pass:p12secret" \
    -name "$COMMON_NAME"

/usr/bin/security import "$WORK_DIR/identity.p12" \
    -k "$KC_PATH" \
    -P "p12secret" \
    -T /usr/bin/codesign \
    -T /usr/bin/security \
    -A

/usr/bin/security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KC_PASS" "$KC_PATH" >/dev/null

echo "==> [3/5] Signing v1 copy of UnboundFS.app with stable designated requirement..."
APP_V1="$WORK_DIR/UnboundFS-v1.app"
/usr/bin/ditto "$APP_SRC" "$APP_V1"
REQ="=designated => identifier \"${BUNDLE_ID}\" and certificate leaf = H\"${SHA1_LOWER}\""

/usr/bin/codesign --force --deep --sign "$SHA1_UPPER" --keychain "$KC_PATH" --requirements "$REQ" "$APP_V1"
/usr/bin/codesign --verify --deep --strict "$APP_V1"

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

/usr/bin/codesign --force --deep --sign "$SHA1_UPPER" --keychain "$KC_PATH" --requirements "$REQ" "$APP_V2"
/usr/bin/codesign --verify --deep --strict "$APP_V2"

DR_V2="$(/usr/bin/codesign -d -r - "$APP_V2" 2>&1 | grep '^designated =>')"
echo "    v2 DR: $DR_V2"

echo "==> [5/5] Verifying byte-identical Designated Requirement across v1 -> v2 update..."
if [[ "$DR_V1" != "$DR_V2" ]]; then
    echo "::error::Designated requirement drifted across update! v1=[$DR_V1] vs v2=[$DR_V2]"
    exit 1
fi

echo "PASS: Persistent local code signing verified on macOS 15 — DR is byte-identical across updates (zero cdhash)!"
