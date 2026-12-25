#!/bin/sh
# Builds .build/Quickhand.app. The signature is ad hoc, so a rebuild loses a permission given to it (spec R40 comes later).
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
swift build --package-path "$root" -c release --product quickhand
app="$root/.build/Quickhand.app/Contents"
mkdir -p "$app/MacOS"
cp -f "$(swift build --package-path "$root" -c release --show-bin-path)/quickhand" "$app/MacOS/quickhand"
cat > "$app/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>dev.quickhand.engine</string>
<key>CFBundleName</key><string>Quickhand</string>
<key>CFBundleExecutable</key><string>quickhand</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$root/.build/Quickhand.app" 2>/dev/null
echo "$app/MacOS/quickhand"
