#!/bin/bash
set -euo pipefail
project=$(cd "$(dirname "$0")/.." && pwd)
config="$HOME/Library/Application Support/MouseShot/signing-identity"
identity=${MOUSESHOT_SIGN_IDENTITY-}
if [[ -z "$identity" && -f "$config" ]]; then
    identity=$(cat "$config")
    if [[ ! "$identity" =~ ^[[:xdigit:]]{40}$ ]]; then
        echo "本地签名配置无效，请核对证书指纹：$config" >&2
        exit 1
    fi
fi
if [[ -z "$identity" ]]; then
    echo "未配置签名身份，使用临时签名。升级后可能需要重新授权录屏。" >&2
    identity=-
fi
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
codesign --force --sign "$identity" --identifier local.mouseshot.desktop "$app"
codesign --verify --strict --all-architectures "$app"
if [[ "$identity" != - ]]; then
    requirement=$(codesign -d -r- "$app" 2>/dev/null)
    if [[ "$requirement" != *"identifier \"local.mouseshot.desktop\""* || "$requirement" == *cdhash* ]]; then
        echo "签名身份未能生成稳定的应用标识，已停止构建。" >&2
        exit 1
    fi
fi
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
