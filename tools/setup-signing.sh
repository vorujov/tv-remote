#!/bin/bash
# One-time: create a self-signed code-signing identity in a private keychain, so
# TVRemote keeps the same signature across rebuilds and macOS keeps its permissions.
set -euo pipefail
DIR="$HOME/tv-remote"
KC="$DIR/signing.keychain-db"
PASSFILE="$DIR/.signing-pass"
CN="TVRemote Local Signing"

if [ -f "$KC" ] && [ -s "$DIR/.signing-id" ]; then exit 0; fi
command -v openssl >/dev/null || { echo "openssl not found"; exit 1; }
mkdir -p "$DIR"
rm -f "$KC"   # a keychain without its identity file is a half-finished earlier run

umask 077
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

head -c 24 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' > "$PASSFILE"
KCPASS=$(cat "$PASSFILE")
P12PASS=$(head -c 16 /dev/urandom | base64 | tr -dc 'A-Za-z0-9')

cat > "$TMP/cfg" <<EOF
[req]
distinguished_name = dn
prompt = no
[dn]
CN = $CN
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF

openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -sha256 \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" -config "$TMP/cfg" -extensions ext 2>/dev/null
openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
  -out "$TMP/id.p12" -passout "pass:$P12PASS"

security create-keychain -p "$KCPASS" "$KC"
security set-keychain-settings "$KC"            # no auto-lock
security unlock-keychain -p "$KCPASS" "$KC"
security import "$TMP/id.p12" -k "$KC" -P "$P12PASS" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k "$KCPASS" "$KC" >/dev/null

security find-identity -v "$KC" | grep -c "$CN" >/dev/null || true
security find-certificate -c "$CN" -Z "$KC" | awk '/SHA-1 hash/ {print $3}' > "$DIR/.signing-id"
echo "created identity $(cat "$DIR/.signing-id")"
