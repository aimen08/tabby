#!/bin/bash
# Sets up the certificate Tabby is signed with, so releases can be cut from this Mac.
#   ./Scripts/setup-signing.sh
#
# macOS ties Accessibility and Screen Recording permission to the signing certificate, and
# Sparkle only installs updates signed with the key in .sparkle-keys/private_key. Both live
# in .sparkle-keys/, which is never committed: BACK THAT FOLDER UP. On a new Mac, copy it
# into the checkout and run this script. If it is lost, every user has to download the next
# version by hand and grant permission again (that is what happened at 1.0.5).
set -euo pipefail
cd "$(dirname "$0")/.."

NAME="Tabby Signing"
P12=".sparkle-keys/signing.p12"
P12_PASSWORD="tabby"   # the file is only as private as the folder it sits in
KEYCHAIN="$HOME/Library/Keychains/tabby-signing.keychain-db"

mkdir -p .sparkle-keys
chmod 700 .sparkle-keys

if [ ! -f "$P12" ]; then
    echo "→ Creating a new signing certificate"
    WORK="$(mktemp -d)"
    trap 'rm -rf "$WORK"' EXIT
    cat > "$WORK/cert.conf" <<CONF
[req]
distinguished_name = name
x509_extensions = extensions
prompt = no
[name]
CN = $NAME
[extensions]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CONF
    # The system's openssl: newer ones write a .p12 the keychain can't read.
    /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 7300 -config "$WORK/cert.conf" \
        -keyout "$WORK/key.pem" -out "$WORK/cert.pem" 2>/dev/null
    /usr/bin/openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -name "$NAME" \
        -out "$P12" -passout "pass:$P12_PASSWORD"
    chmod 600 "$P12"
fi

# A keychain of its own with no password, so codesign can use the key without a prompt.
if [ ! -f "$KEYCHAIN" ]; then
    echo "→ Creating $KEYCHAIN"
    security create-keychain -p "" "$KEYCHAIN"
    security set-keychain-settings "$KEYCHAIN"   # no auto-lock
    security unlock-keychain -p "" "$KEYCHAIN"
    security import "$P12" -k "$KEYCHAIN" -P "$P12_PASSWORD" -T /usr/bin/codesign >/dev/null
    security set-key-partition-list -S apple-tool:,apple: -s -k "" "$KEYCHAIN" >/dev/null

    # codesign only looks in keychains on the search list.
    SEARCH=()
    while IFS= read -r line; do
        SEARCH+=("$(sed -E 's/^[[:space:]]*"(.*)"[[:space:]]*$/\1/' <<< "$line")")
    done < <(security list-keychains -d user)
    [ "${#SEARCH[@]}" -gt 0 ] || { echo "✗ Couldn't read the keychain search list"; exit 1; }
    security list-keychains -d user -s "${SEARCH[@]}" "$KEYCHAIN"
fi

security unlock-keychain -p "" "$KEYCHAIN"
security find-identity -p codesigning "$KEYCHAIN" | grep -q "\"$NAME\"" \
    || { echo "✗ \"$NAME\" isn't in $KEYCHAIN (delete it and run this again)"; exit 1; }
echo "$NAME" > .signing-identity
echo "✓ Signing as \"$NAME\""
