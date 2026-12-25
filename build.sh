#!/bin/sh
# Builds and signs .build/Quickhand.app and prints the path of its binary.
#
# macOS ties a permission to the signature. Without a signing identity the signature is ad hoc and changes with every build,
# so every rebuild loses the permission. To keep it, name a code signing certificate of your keychain, a self-signed one will do:
#   QUICKHAND_SIGN_IDENTITY="My certificate" ./build.sh      once, or
#   echo "My certificate" > signing-identity.txt             for every build, git ignores the file
# How to make one is in docs/signing.md. No key or certificate belongs into this repository.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
identity=${QUICKHAND_SIGN_IDENTITY:-}
if [ -z "$identity" ] && [ -f "$root/signing-identity.txt" ]; then identity=$(head -n 1 "$root/signing-identity.txt"); fi

swift build --package-path "$root" -c release --product quickhand
binary="$(swift build --package-path "$root" -c release --show-bin-path)/quickhand"
# Next to the old one and swapped at the end: writing into the bundle of a running engine would end it.
app="$root/.build/Quickhand.app"
rm -rf "$app.new" "$app.old"
mkdir -p "$app.new/Contents/MacOS"
cp "$binary" "$app.new/Contents/MacOS/quickhand"
cat > "$app.new/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>dev.quickhand.engine</string>
<key>CFBundleName</key><string>Quickhand</string>
<key>CFBundleExecutable</key><string>quickhand</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$("$binary" --version | cut -d' ' -f2)</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
# The hardened runtime keeps another program from loading its code into the one that holds the permission.
if ! said=$(codesign --force --options runtime --timestamp=none --sign "${identity:--}" "$app.new" 2>&1); then
  echo "$said" >&2
  echo "not signed with \"${identity:-ad hoc}\", and the app from the last build is unchanged. See docs/signing.md" >&2
  exit 1
fi
codesign --verify --strict "$app.new"
if [ -e "$app" ]; then mv "$app" "$app.old"; fi
mv "$app.new" "$app"
rm -rf "$app.old"
echo "$app/Contents/MacOS/quickhand"
