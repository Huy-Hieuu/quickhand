#!/bin/sh
# Builds Quickhand.app and puts it into ~/Applications, where macOS can list it in Accessibility.
# Usage: install.sh [FOLDER]
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
folder=${1:-$HOME/Applications}
app="$folder/Quickhand.app"
"$root/build.sh" >/dev/null
new="$root/.build/Quickhand.app"
# What macOS ties a permission to.
rule() { codesign -d -r- "$1" 2>/dev/null | sed 's/^# //' | grep '^designated' || echo none; }
was=none
if [ -e "$app" ]; then
  was=$(rule "$app")
  "$app/Contents/MacOS/quickhand" stop >/dev/null 2>&1 || true
fi
mkdir -p "$folder"
rm -rf "$app.new"
cp -R "$new" "$app.new"
rm -rf "$app"
mv "$app.new" "$app"
codesign --verify --strict "$app"
echo "installed: $app"
case $(rule "$app") in
  *cdhash*) echo "signature: ad hoc. The next build loses the permission, ./make-certificate.sh prevents that." ;;
  "$was") echo "signature: the same as before, so a permission that was given stays." ;;
  *) echo "signature: new. Give the permission once: System Settings > Privacy & Security > Accessibility > + > $app" ;;
esac
