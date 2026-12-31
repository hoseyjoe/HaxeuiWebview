#!/bin/sh
# Builds look.hdll (test/look_mac.m) into build/test, for the checks on macOS. They run it themselves.
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
HL_BIN=$(command -v hl)
: "${HASHLINK:=$(dirname "$(dirname "$HL_BIN")")}"
ARCH_FLAGS=""
for arch in ${ARCHS:-$(lipo -archs "$HL_BIN")}; do ARCH_FLAGS="$ARCH_FLAGS -arch $arch"; done
mkdir -p "$HERE/../build/test"
clang $ARCH_FLAGS -O2 -fPIC -fno-objc-arc -shared -install_name @rpath/look.hdll -I "$HASHLINK/include" \
    "$HERE/look_mac.m" -o "$HERE/../build/test/look.hdll" -L "$HASHLINK/lib" -lhl -framework Cocoa -framework ImageIO
