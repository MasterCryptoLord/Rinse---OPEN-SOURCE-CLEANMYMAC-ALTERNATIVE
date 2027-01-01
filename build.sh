#!/bin/bash
# Usage: build.sh VERSION OWNER/REPO. Runs on a Mac. Tests, builds dist/Rinse.app and dist/Rinse.zip.
set -euo pipefail
cd "$(dirname "$0")"
VERSION=$1 REPO=$2
rm -rf dist && mkdir -p dist/fixture dist/Rinse.iconset dist/Rinse.app/Contents/{MacOS,Resources}
A=dist/Rinse.app/Contents
swiftc -O -swift-version 5 Sources/Core.swift Sources/Offload.swift Sources/Release.swift tests/update-checks.swift tests/main.swift -o dist/check
dist/check "$PWD/dist/fixture"
for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -parse-as-library -target "$arch-apple-macos13.0" Sources/*.swift -o "dist/Rinse-$arch"
done
lipo -create dist/Rinse-arm64 dist/Rinse-x86_64 -output "$A/MacOS/Rinse"
sed -e "s|@VERSION@|$VERSION|g" -e "s|@REPO@|$REPO|" Info.plist > "$A/Info.plist"
for n in 16 32 128 256 512; do
  "$A/MacOS/Rinse" --icon "dist/Rinse.iconset/icon_${n}x${n}.png" "$n"
  "$A/MacOS/Rinse" --icon "dist/Rinse.iconset/icon_${n}x${n}@2x.png" "$((n * 2))"
done
iconutil -c icns dist/Rinse.iconset -o "$A/Resources/Rinse.icns"
# With a certificate, macOS sees every version as the same app and keeps its permissions.
codesign --force -s "${SIGN_ID:--}" dist/Rinse.app
codesign --verify --strict dist/Rinse.app
ditto -c -k --keepParent dist/Rinse.app dist/Rinse.zip
