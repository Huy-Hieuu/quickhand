#!/bin/sh
# Builds .build/fixtures/QHWeb.app: a pinned Electron with the page of this folder in it. Apple silicon only, downloads about 120 MB once.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
out="$here/../../../.build/fixtures"
version=45.8.2
sum=4b70082b29acbb746d1a0d4f20290ca7f988f2c07a29a2082b2b3b88bac79b1e
mkdir -p "$out"
zip="$out/electron-$version.zip"
if ! echo "$sum  $zip" | shasum -a 256 -c - >/dev/null 2>&1; then
  curl -fsSL "https://github.com/electron/electron/releases/download/v$version/electron-v$version-darwin-arm64.zip" -o "$zip"
  echo "$sum  $zip" | shasum -a 256 -c - >/dev/null || { rm -f "$zip"; echo "Electron: the checksum differs" >&2; exit 1; }
fi
app="$out/QHWeb.app"
if [ "$(cat "$out/QHWeb.version" 2>/dev/null)" != "$version" ] || [ ! -d "$app" ]; then
  tmp=$(mktemp -d)
  ditto -x -k "$zip" "$tmp"
  rm -rf "$app"
  mv "$tmp/Electron.app" "$app"
  rm -rf "$tmp"
  echo "$version" > "$out/QHWeb.version"
fi
mkdir -p "$app/Contents/Resources/app"
cp "$here/package.json" "$here/main.js" "$here/index.html" "$app/Contents/Resources/app/"
for pair in CFBundleIdentifier=dev.quickhand.fixture.web CFBundleName=QHWeb CFBundleDisplayName=QHWeb; do
  plutil -replace "${pair%%=*}" -string "${pair##*=}" "$app/Contents/Info.plist"
done
codesign --force --sign - "$app" 2>/dev/null
