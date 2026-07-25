#!/usr/bin/env bash
#
# Creates the local code-signing identity that Scripts/build-app.sh signs with.
#
# Why this exists: macOS attaches Microphone and Screen Recording grants to an app's signing
# identity. An ad-hoc signature has no identity beyond the hash of the binary, so every rebuild
# is a different app to TCC — the grant stops applying, and since a record already exists the
# system denies capture instead of prompting again. Granting the permission then appears to do
# nothing at all. A fixed certificate keeps the identity stable, so it is granted once.
#
# The certificate is self-signed and trusted by nothing. That is fine for running the app on
# this machine, and it is not a substitute for a Developer ID when shipping to anyone else.
#
# Run once:  Scripts/create-signing-identity.sh
# Undo:      security delete-keychain voicelog-signing.keychain
#
# The keychain holds nothing but this certificate and has an empty password, so codesign can
# reach the key during a build without putting up a dialog. That matters in headless and remote
# sessions, where there is nobody to click it. Its only power is signing builds under a name no
# system trusts, so an empty password costs nothing here — do not reuse the arrangement for a
# certificate that is worth something.

set -euo pipefail

IDENTITY="VoiceLog Local Signing"
KEYCHAIN="voicelog-signing.keychain"
KEYCHAIN_PATH="$HOME/Library/Keychains/${KEYCHAIN}-db"

if security find-identity -p codesigning | grep -q "$IDENTITY"; then
    echo "==> '$IDENTITY' already exists — nothing to do."
    echo "    Rebuild with Scripts/build-app.sh and it will be used."
    exit 0
fi

WORK="$(mktemp -d)"
# The private key passes through here on its way into the keychain; it must not outlive this run.
trap 'rm -rf "$WORK"' EXIT

echo "==> Generating a self-signed code-signing certificate"
# LibreSSL ships with macOS and has no `-ext`, so the extensions go in through -addext.
# codeSigning is what makes this usable as an identity rather than an ordinary TLS certificate.
openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -keyout "$WORK/key.pem" -out "$WORK/cert.pem" \
    -subj "/CN=$IDENTITY" \
    -addext "basicConstraints=critical,CA:false" \
    -addext "keyUsage=critical,digitalSignature" \
    -addext "extendedKeyUsage=critical,codeSigning" 2>/dev/null

# macOS cannot verify a PKCS#12 built with an empty password, so the bundle gets one. It is a
# transport password for a file deleted moments later, not a stored secret.
openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -out "$WORK/id.p12" \
    -passout "pass:voicelog" -name "$IDENTITY" 2>/dev/null

echo "==> Creating $KEYCHAIN"
security create-keychain -p "" "$KEYCHAIN"
# Without this the keychain relocks on a timer, and mid-build codesign starts asking for a
# password that was never set.
security set-keychain-settings "$KEYCHAIN"
security unlock-keychain -p "" "$KEYCHAIN"

security import "$WORK/id.p12" -k "$KEYCHAIN" -P "voicelog" -T /usr/bin/codesign -A

# The step that actually stops the "codesign wants to use a key" dialog: it records that
# codesign may use this key unattended. Without it, signing blocks waiting for a click.
security set-key-partition-list \
    -S apple-tool:,apple:,codesign: -s -k "" "$KEYCHAIN" >/dev/null 2>&1

# `list-keychains -s` replaces the search list rather than adding to it, so the existing entries
# are read back and passed through. Dropping the login keychain here would hide every other
# credential on the machine from every tool that looks one up.
CURRENT="$(security list-keychains -d user | tr -d '"' | xargs)"
if [[ "$CURRENT" != *"$KEYCHAIN"* ]]; then
    # shellcheck disable=SC2086
    security list-keychains -d user -s $CURRENT "$KEYCHAIN_PATH"
fi

echo "==> Done"
security find-identity -p codesigning | grep "$IDENTITY" || true
echo
echo "    Next: Scripts/build-app.sh, then grant Microphone and Screen Recording once."
echo "    Later rebuilds keep those grants."
