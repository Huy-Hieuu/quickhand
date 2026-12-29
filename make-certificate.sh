#!/bin/sh
# Once per Mac: makes a self-signed code signing certificate in the login keychain, and tells ./build.sh to use it.
# With it every rebuild is the same app for macOS, so the Accessibility permission is given once. See docs/signing.md.
# Usage: make-certificate.sh [KEYCHAIN]     another keychain is for trying it out
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
name="Quickhand signing"
keychain=${1:-$(security login-keychain | tr -d ' "')}
if security find-certificate -c "$name" "$keychain" >/dev/null 2>&1; then
  # A second one with the same name would be another identity, and the permission would have to be given again.
  echo "\"$name\" is there already, nothing was made."
else
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  umask 077
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=$name" -keyout "$tmp/key.pem" -out "$tmp/cert.pem" \
    -addext basicConstraints=critical,CA:false -addext keyUsage=critical,digitalSignature -addext extendedKeyUsage=critical,codeSigning 2>/dev/null
  password=$(/usr/bin/openssl rand -hex 16)
  /usr/bin/openssl pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" -name "$name" -out "$tmp/both.p12" -passout "pass:$password"
  # Only codesign may use the key, and macOS asks once before the first time: Always Allow.
  security import "$tmp/both.p12" -k "$keychain" -P "$password" -T /usr/bin/codesign >/dev/null
  echo "made \"$name\", good for 10 years, in $keychain"
fi
if [ $# -eq 0 ]; then echo "$name" > "$root/signing-identity.txt"; fi
