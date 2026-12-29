#!/bin/sh
# Builds the fixture apps into .build/fixtures: one binary, one bundle per fixture.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd -P)
swift build --package-path "$root" --product fixture
bin=$(swift build --package-path "$root" --show-bin-path)/fixture
for spec in form:QHForm list:QHList user:QHUser triple:QHTriple chat:QHChat; do
  kind=${spec%%:*} name=${spec##*:}
  app="$root/.build/fixtures/$name.app/Contents"
  mkdir -p "$app/MacOS"
  cp -f "$bin" "$app/MacOS/$name"
  cat > "$app/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>dev.quickhand.fixture.$kind</string>
<key>CFBundleName</key><string>$name</string>
<key>CFBundleExecutable</key><string>$name</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>NSHighResolutionCapable</key><true/>
<key>QHFixture</key><string>$kind</string>
</dict></plist>
PLIST
  codesign --force --sign - "$root/.build/fixtures/$name.app" 2>/dev/null
done
