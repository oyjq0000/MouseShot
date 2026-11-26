#!/bin/bash
set -euo pipefail
project=$(cd "$(dirname "$0")" && pwd)
app="$project/dist/MouseShot.app"
destdir=${1:-"$HOME/Applications"}
dest="$destdir/MouseShot.app"
if [[ ! -d "$app" ]]; then "$project/Scripts/build.sh"; fi
codesign --verify --strict "$app"
mkdir -p "$destdir"
if [[ -e "$dest" ]]; then
    echo "目标已存在，未覆盖。请先退出旧版并将它移走：$dest" >&2
    exit 1
fi
stage=$(mktemp -d "$destdir/.MouseShot.XXXXXX")
trap 'rm -rf "$stage"' EXIT
ditto "$app" "$stage/MouseShot.app"
codesign --verify --strict "$stage/MouseShot.app"
mv "$stage/MouseShot.app" "$dest"
echo "已安装：$dest"
