#!/usr/bin/env bash
# WordTick 一键启动：安装到 C:\Users\<you>\WordTick 并启动
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$(wslpath -w "$here/install.ps1")" -Start | tr -d '\r'
