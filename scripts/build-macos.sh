#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
BUILD="${1:-$ROOT/build}"
mkdir -p "$BUILD"
BUILD="$(cd "$BUILD" && pwd)"
APP="$BUILD/HoldSpeak.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$BUILD/cache"
cp Info.plist "$APP/Contents/Info.plist"
for ARCH in arm64 x86_64; do
  swiftc -module-cache-path "$BUILD/cache" -target "$ARCH-apple-macosx12.0" \
    -framework AppKit -framework AVFoundation -framework Speech -framework ApplicationServices -framework Carbon \
    Sources/HoldSpeak.swift -o "$BUILD/HoldSpeak-$ARCH"
done
lipo -create "$BUILD/HoldSpeak-arm64" "$BUILD/HoldSpeak-x86_64" -output "$APP/Contents/MacOS/HoldSpeak"
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"
xattr -cr "$APP"
codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict "$APP"
echo "Built $APP"
