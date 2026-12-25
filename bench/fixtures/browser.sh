#!/bin/sh
# Puts a pinned "Chrome for Testing" into .build/fixtures for F4. Apple silicon only, downloads about 200 MB once.
# It gets a bundle id of its own, so allowing it allows neither the browser a person uses nor the same test browser of another tool.
set -eu
out=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd -P)/.build/fixtures
version=159.0.8154.112
sum=5e17989f49537c43cc79c976d395f59fdae24d3e5c819922fd7ead662d9ad743
mkdir -p "$out"
zip="$out/chrome-$version.zip"
if ! echo "$sum  $zip" | shasum -a 256 -c - >/dev/null 2>&1; then
  curl -fsSL "https://storage.googleapis.com/chrome-for-testing-public/$version/mac-arm64/chrome-mac-arm64.zip" -o "$zip"
  echo "$sum  $zip" | shasum -a 256 -c - >/dev/null || { rm -f "$zip"; echo "Chrome for Testing: the checksum differs" >&2; exit 1; }
fi
[ -d "$out/chrome-$version" ] && exit 0
tmp=$(mktemp -d "$out/unpack.XXXXXX")
ditto -x -k "$zip" "$tmp"
app="$tmp/chrome-mac-arm64/Google Chrome for Testing.app"
plutil -replace CFBundleIdentifier -string dev.quickhand.fixture.browser "$app/Contents/Info.plist"
plutil -replace CFBundleName -string QHBrowser "$app/Contents/Info.plist"
plutil -replace CFBundleDisplayName -string QHBrowser "$app/Contents/Info.plist"
codesign --force --sign - "$app" 2>/dev/null
mv "$tmp/chrome-mac-arm64" "$out/chrome-$version"
rmdir "$tmp"
