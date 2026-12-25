#!/bin/sh
# Builds build/PintPour.app with only the Command Line Tools. Pass "test" to
# run the tests instead, which need pint installed.
set -eu
cd "$(dirname "$0")"
target="$(uname -m)-apple-macos14.0"
mkdir -p build

if [ "${1:-}" = test ]; then
  swiftc -swift-version 5 -parse-as-library -D TESTING -target "$target" Sources/*.swift Tests/*.swift -o build/tests
  exec build/tests
fi

app=build/PintPour.app
rm -rf "$app" build/AppIcon.iconset
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
swiftc -swift-version 5 -O -parse-as-library -target "$target" Sources/*.swift -o "$app/Contents/MacOS/PintPour" &
swiftc -swift-version 5 Sources/Glass.swift Tools/main.swift -o build/icontool
build/icontool build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o "$app/Contents/Resources/AppIcon.icns"
wait
cp Info.plist "$app/Contents/Info.plist"
cp THIRD_PARTY.md "$app/Contents/Resources/"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
echo "Built $(pwd)/$app"
