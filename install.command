#!/bin/bash
set -euo pipefail
project=$(cd "$(dirname "$0")" && pwd)
app="$project/dist/MouseShot.app"
mode=install
case ${1-} in
    --upgrade|--migrate-signing) mode=$1; shift ;;
    -*) echo "用法：./install.command [--upgrade|--migrate-signing] [目标目录]" >&2; exit 2 ;;
esac
destdir=${1:-"$HOME/Applications"}
dest="$destdir/MouseShot.app"
if [[ "$mode" == install && ( -e "$dest" || -L "$dest" ) ]]; then
    echo "目标已存在，未覆盖。请使用 --upgrade 核验签名后升级：$dest" >&2
    exit 1
fi
if [[ "$mode" != install || ! -d "$app" ]]; then
    "$project/Scripts/build.sh"
fi
mkdir -p "$destdir"
stage=$(mktemp -d "$destdir/.MouseShot.XXXXXX")
trap 'rm -rf "$stage"' EXIT
candidate="$stage/MouseShot.app"
ditto "$app" "$candidate"
verify_app() {
    codesign --verify --all-architectures --strict -R='identifier "local.mouseshot.desktop"' "$1"
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist")" == local.mouseshot.desktop ]]
}
verify_app "$candidate"
if [[ "$mode" == install ]]; then
    mv -n "$candidate" "$dest"
    [[ ! -e "$candidate" ]]
else
    if [[ ! -d "$dest" || -L "$dest" ]]; then
        echo "目标必须是已安装的 MouseShot.app：$dest" >&2
        exit 1
    fi
    verify_app "$dest"
    old_rule=$(codesign -d -r- "$dest" 2>/dev/null | sed -nE 's/^(# )?designated => //p')
    new_rule=$(codesign -d -r- "$candidate" 2>/dev/null | sed -nE 's/^(# )?designated => //p')
    if [[ -z "$old_rule" || -z "$new_rule" || "$new_rule" == *cdhash* ]]; then
        echo "升级需要稳定的签名身份，请先配置代码签名证书。" >&2
        exit 1
    fi
    if [[ "$mode" == --migrate-signing ]]; then
        if [[ "$old_rule" != cdhash* ]]; then
            echo "仅临时签名的旧版可迁移，请使用 --upgrade。" >&2
            exit 1
        fi
        echo "首次切换签名后，macOS 可能要求重新授权录屏。" >&2
    elif ! codesign --verify --strict --all-architectures -R="$old_rule" "$candidate" ||
         ! codesign --verify --strict --all-architectures -R="$new_rule" "$dest"; then
        echo "新旧签名身份不兼容，已停止升级。首次从临时签名切换可使用 --migrate-signing。" >&2
        exit 1
    fi
    # The two directories are on the same volume. A failed swap leaves the existing app in place.
    /usr/bin/swift - "$candidate" "$dest" <<'SWIFT'
import AppKit
import Darwin

let candidate = CommandLine.arguments[1]
let installed = CommandLine.arguments[2]
let installedURL = URL(fileURLWithPath: installed).resolvingSymlinksInPath()
let instances = NSRunningApplication.runningApplications(withBundleIdentifier: "local.mouseshot.desktop")
if instances.contains(where: { $0.bundleURL?.resolvingSymlinksInPath() == installedURL }) {
    print("请保存截图并退出 MouseShot 后再升级。")
    exit(1)
}
guard renameatx_np(AT_FDCWD, candidate, AT_FDCWD, installed, UInt32(RENAME_SWAP)) == 0 else {
    perror("MouseShot")
    exit(1)
}
SWIFT
fi
echo "已安装：$dest"
