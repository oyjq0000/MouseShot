#!/bin/bash
set -euo pipefail
project=$(cd "$(dirname "$0")" && pwd)
dest="$HOME/Applications/MouseShot.app"
if [[ ! -d "$dest" || -L "$dest" ]]; then
    echo "未找到本用户安装的 MouseShot。首次安装请运行 install.command。" >&2
    exit 1
fi
if [[ -z "${MOUSESHOT_SIGN_IDENTITY-}" && ! -f "$HOME/Library/Application Support/MouseShot/signing-identity" ]]; then
    echo "尚未配置本机代码签名证书。请参阅 README 的「本机升级与屏幕录制权限」。" >&2
    exit 1
fi
"$project/install.command" --upgrade "$HOME/Applications"
/usr/bin/open "$dest"
