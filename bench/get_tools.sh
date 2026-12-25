#!/bin/sh
# Puts the compared tools into .build/tools, at the versions docs/research.md names. Apple silicon only.
# Needs curl, python3 and, for axcli and agentcursor, cargo. A tool that cannot be had is reported and skipped.
set -u
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
dir="$root/.build/tools"
mkdir -p "$dir"

release() { # name url sha256
  [ -d "$dir/$1" ] && { echo "$1: already there"; return; }
  tmp=$(mktemp -d)
  if curl -fsSL "$2" -o "$tmp/a.tar.gz" && echo "$3  $tmp/a.tar.gz" | shasum -a 256 -c - >/dev/null 2>&1 &&
    mkdir "$tmp/x" && tar xzf "$tmp/a.tar.gz" -C "$tmp/x"; then mv "$tmp/x" "$dir/$1" && echo "$1: ready"
  else echo "$1: FAILED to download or the checksum differs"; fi
  rm -rf "$tmp"
}

source_of() { # name repository commit
  [ -d "$dir/$1" ] && return
  tmp=$(mktemp -d)
  curl -fsSL "https://codeload.github.com/$2/tar.gz/$3" | tar xz -C "$tmp" --strip-components 1 && mv "$tmp" "$dir/$1"
}

release agent-desktop https://github.com/lahfir/agent-desktop/releases/download/v1.4.1/agent-desktop-v1.4.1-aarch64-apple-darwin.tar.gz \
  2954c39e95c9091092f3a7422be3c996cb272022dcc4e1bbe4ebb2263f61c038
release cua-driver https://github.com/trycua/cua/releases/download/cua-driver-rs-v0.86.0/cua-driver-rs-0.86.0-darwin-arm64-binary.tar.gz \
  412c00fce748136335e64c15fc71fa333bf4233a9cdbfce57e8ffbc4270057ce
release peekaboo https://github.com/openclaw/Peekaboo/releases/download/v4.11.1/peekaboo-macos-arm64.tar.gz \
  9f85be8ec2129f6c9bb7d1f2cd54f3023c4b7489731ea0051bd3976263ff7fe4
release axmd https://github.com/elix1er/axmd/releases/download/v0.1.0/axmd-v0.1.0-macos-universal.tar.gz \
  041223d0b15248d9f4dc2c8a20cccbd54dc760a7ba0d336fbf2c0175f95ac541

if command -v cargo >/dev/null; then
  source_of axcli andelf/axcli ce6ef8e65d210fbcf4f8d3d8d8d4bbeda5d2fde6
  source_of agentcursor kumard3/agentcursor 78998fea24a0959a945f58abcb39eca542b26a43
  cargo build -q --release --locked --manifest-path "$dir/axcli/Cargo.toml" && echo "axcli: ready" || echo "axcli: FAILED to build"
  cargo build -q --release --locked --manifest-path "$dir/agentcursor/rust/Cargo.toml" && echo "agentcursor: ready" || echo "agentcursor: FAILED to build"
else echo "axcli, agentcursor: skipped, they need cargo (https://rustup.rs)"; fi

source_of computer-harness huytieu/computer-harness cea3a9459d08e1eeafefe0fc4b6c2fa39dc31129
{ [ -d "$dir/ch-venv" ] || /usr/bin/python3 -m venv "$dir/ch-venv"; } &&
  "$dir/ch-venv/bin/python" -m pip install -q --disable-pip-version-check pillow==11.3.0 pyobjc-core==11.1 pyobjc-framework-ApplicationServices==11.1 \
    pyobjc-framework-Cocoa==11.1 pyobjc-framework-CoreText==11.1 pyobjc-framework-Quartz==11.1 "$dir/computer-harness" &&
  echo "computer-harness: ready" || echo "computer-harness: FAILED to install"
