#!/bin/bash
set -euo pipefail
project=$(cd "$(dirname "$0")/.." && pwd)
out="$project/dist"
mkdir -p "$out"
stage=$(mktemp -d "$out/.build.XXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/MouseShot.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$project/Resources/MouseShot.icns" "$app/Contents/Resources/"
cp "$project/LICENSE" "$app/Contents/Resources/LICENSE"
cp "$project/Resources/Info.plist" "$app/Contents/Info.plist"
for arch in arm64 x86_64; do
    xcrun swiftc -O -swift-version 5 -target "$arch-apple-macos14.0" "$project"/Sources/*.swift -o "$stage/$arch"
done
xcrun lipo -create "$stage/arm64" "$stage/x86_64" -output "$app/Contents/MacOS/MouseShot"
codesign --force --sign - --identifier local.mouseshot.desktop "$app"
codesign --verify --strict "$app"
# Replace only a previous application built with this identifier.
dest="$out/MouseShot.app"
if [[ -e "$dest" ]]; then
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$dest/Contents/Info.plist")" == local.mouseshot.desktop ]]
    mv "$dest" "$stage/previous.app"
fi
if ! mv "$app" "$dest"; then
    [[ ! -d "$stage/previous.app" ]] || mv "$stage/previous.app" "$dest"
    exit 1
fi
echo "$dest"
