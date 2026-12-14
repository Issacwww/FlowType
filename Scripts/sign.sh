#!/bin/bash
# Keep a single non-exportable signing identity, isolated from the login keychain.
set -euo pipefail
umask 077
dir="$HOME/Library/Application Support/FlowType/signing"
mkdir -p "$dir"
kc="$dir/FlowType.keychain-db"
if [[ ! -f "$kc" ]]; then
    [[ ! -f "$dir/leaf.cer" ]] || { echo "Signing keychain missing, refusing to change the identity." >&2; exit 1; }
    openssl=/usr/bin/openssl
    work=$(mktemp -d "$dir/temp.XXXXXXXX")
    trap 'rm -rf "$work"' EXIT
    cat > "$work/ssl.cnf" <<'CFG'
[req]
distinguished_name=dn
prompt=no
x509_extensions=ext
[dn]
CN=FlowType Local Code Signing
[ext]
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
subjectKeyIdentifier=hash
CFG
    "$openssl" rand -hex 32 > "$dir/password"
    pw=$(cat "$dir/password")
    "$openssl" req -x509 -newkey rsa:3072 -nodes -days 7300 -sha256 -config "$work/ssl.cnf" -keyout "$work/key.pem" -out "$work/cert.pem" 2>/dev/null
    "$openssl" pkcs12 -export -out "$work/import.p12" -inkey "$work/key.pem" -in "$work/cert.pem" -passout "file:$dir/password"
    security create-keychain -p "$pw" "$kc"
    security unlock-keychain -p "$pw" "$kc"
    security import "$work/import.p12" -k "$kc" -P "$pw" -x -T /usr/bin/codesign
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$pw" "$kc" >/dev/null
    "$openssl" x509 -in "$work/cert.pem" -outform DER -out "$dir/leaf.cer"
fi
security unlock-keychain -p "$(cat "$dir/password")" "$kc"
trap 'security lock-keychain "$kc"; if [[ -n "${work:-}" ]]; then rm -rf "$work"; fi' EXIT
sha=$(shasum -a 1 "$dir/leaf.cer" | cut -d' ' -f1)
/usr/bin/codesign --force --keychain "$kc" --timestamp=none --options runtime --entitlements "$(dirname "$0")/../App/Entitlements.plist" \
    --identifier local.flowtype.input -r="designated => identifier \"local.flowtype.input\" and certificate leaf = H\"$sha\"" \
    --sign "$sha" "$1"
/usr/bin/codesign --verify --strict --verbose=2 "$1"
