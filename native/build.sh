#!/bin/sh
# Puts webview.hdll (HashLink native extension) into build/heaps, where the apps take it from:
# what build.bat does, on macOS. The source and what it needs to build are HaxeUI 3's: see its
# backends/haxeui-heaps/native/build.sh.
set -e
HERE=$(cd "$(dirname "$0")" && pwd)

# The same checkout as in heaps-hl-mac.hxml
: "${HAXEUI3:=$HERE/../../HAXEUI3_POC}"

"$HAXEUI3/backends/haxeui-heaps/native/build.sh"

mkdir -p "$HERE/../build/heaps"
cp "$HAXEUI3/backends/haxeui-heaps/native/bin/webview.hdll" "$HERE/../build/heaps/"
echo "Copied to build/heaps/webview.hdll"
