#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p build
work=$(mktemp -d build/stage.XXXXXX)
trap 'rm -rf "$work"' EXIT
app="$work/MicBridge.app"
mkdir -p "$app/Contents/MacOS"
cp Info.plist "$app/Contents/"
xcrun swiftc -module-cache-path build/cache -swift-version 5 -target arm64-apple-macos14.0 -O Bridge.swift -o "$app/Contents/MacOS/MicBridge"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
"$app/Contents/MacOS/MicBridge" --test
ditto -c -k --keepParent "$app" build/MicBridge-1.0-arm64.zip
shasum -a 256 build/MicBridge-1.0-arm64.zip
