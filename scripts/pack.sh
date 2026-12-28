#!/usr/bin/env bash
# Skybreak.dmg to download and Skybreak.zip for the updater. $1: the app. $2: the folder they go in.
set -euo pipefail
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
out="$2"
mkdir -p "$out"
ditto "$1" "$work/Skybreak.app" && ln -s /Applications "$work/Applications"
# Now and then macOS still holds on to the last one ("Resource busy"), and it works a moment later.
image() { hdiutil create -ov -volname Skybreak -srcfolder "$work" -format UDZO "$out/Skybreak.dmg"; }
image || { sleep 5; image; }
ditto -c -k --keepParent "$1" "$out/Skybreak.zip"
