#!/bin/zsh
# One-time setup on the machine that makes releases. Creates, in ~/Library/Application Support/Parallax Release:
#   ed25519.key            Sparkle update-signing key. Its public half goes in scripts/sparkle_public_key.
#   signing.keychain-db    A private keychain holding a self-signed code-signing certificate, "Parallax Self-Signed".
#   keychain-password      Its password.
# Without an Apple Developer account Parallax can't be notarized. Signing every release with the same certificate
# still matters: macOS ties folder access and Full Disk Access to the signature, so they carry over between updates.
# BACK UP THIS FOLDER. Without ed25519.key, existing installs can't verify new updates.
set -euo pipefail
cd "$(dirname "$0")/.."
DIR="$HOME/Library/Application Support/Parallax Release"
mkdir -p "$DIR"; chmod 700 "$DIR"

if [[ ! -f "$DIR/ed25519.key" ]]; then
  pub=$(swift scripts/sparkle_key.swift "$DIR/ed25519.key")
  print -r -- "$pub" > scripts/sparkle_public_key
  echo "Created the Sparkle signing key. Public key: $pub (saved to scripts/sparkle_public_key — commit it)."
else
  echo "Sparkle signing key already exists."
fi

KC="$DIR/signing.keychain-db"
if [[ ! -f "$KC" ]]; then
  PW=$(/usr/bin/openssl rand -hex 24)
  print -rn -- "$PW" > "$DIR/keychain-password"; chmod 600 "$DIR/keychain-password"
  TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
  cat > "$TMP/cert.cnf" <<'CNF'
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = Parallax Self-Signed
O = Parallax
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
CNF
  # The system LibreSSL writes PKCS#12 files the macOS keychain can read.
  /usr/bin/openssl req -x509 -newkey rsa:3072 -nodes -keyout "$TMP/key.pem" -out "$TMP/cert.pem" -days 7300 -config "$TMP/cert.cnf" 2>/dev/null
  /usr/bin/openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -out "$TMP/id.p12" -passout "pass:$PW" -name "Parallax Self-Signed"
  # Creating a keychain adds it to the search list; put the list back so nothing else changes.
  before=("${(@f)$(security list-keychains -d user | tr -d ' "')}")
  security create-keychain -p "$PW" "$KC"
  security list-keychains -d user -s "${before[@]}"
  security set-keychain-settings "$KC"   # no auto-lock timeout
  security unlock-keychain -p "$PW" "$KC"
  security import "$TMP/id.p12" -k "$KC" -P "$PW" -T /usr/bin/codesign >/dev/null
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$PW" "$KC" >/dev/null
  echo "Created the self-signed certificate “Parallax Self-Signed” in $KC."
else
  echo "Signing keychain already exists."
fi
echo
echo "Back up: $DIR"
