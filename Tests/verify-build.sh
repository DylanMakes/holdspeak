#!/bin/bash
set -euo pipefail
APP="${1:?Pass the path to HoldSpeak.app}"
plutil -lint "$APP/Contents/Info.plist"
test -x "$APP/Contents/MacOS/HoldSpeak"
lipo "$APP/Contents/MacOS/HoldSpeak" -verify_arch arm64 x86_64
codesign --verify --deep --strict "$APP"
/usr/libexec/PlistBuddy -c 'Print :NSMicrophoneUsageDescription' "$APP/Contents/Info.plist" >/dev/null
/usr/libexec/PlistBuddy -c 'Print :NSSpeechRecognitionUsageDescription' "$APP/Contents/Info.plist" >/dev/null
echo "Universal build, signature and permission descriptions verified."
