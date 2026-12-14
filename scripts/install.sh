#!/bin/sh
# 编译并安装到 /Applications/Murmur.app。已有同名 App 时先问再覆盖；正在运行的 Murmur 会先退出。
# 「登录时启动」在 Murmur 的设置窗口里开关（SMAppService，需要 App 在「应用程序」里）。
set -eu
cd "$(dirname "$0")/.."
DEST=${MURMUR_INSTALL_DEST:-/Applications/Murmur.app}   # 测试时可改到别处

scripts/build-app.sh

if [ -e "$DEST" ]; then
  printf '%s 已存在，覆盖吗？[y/N] ' "$DEST"
  read -r answer
  case "$answer" in y|Y|yes) ;; *) echo "没有覆盖，新版在 build/Murmur.app"; exit 0 ;; esac
fi

if pgrep -x Murmur >/dev/null 2>&1; then
  echo "请先保存录音并退出 Murmur，再重新安装。" >&2
  exit 1
fi
case "$DEST" in */Murmur.app) ;; *) exit 2 ;; esac
if [ -e "$DEST" ]; then mv "$DEST" "$DEST.backup-$(date +%s)"; fi
cp -R build/Murmur.app "$DEST"
echo "已安装 $DEST"
[ -n "${MURMUR_INSTALL_DEST:-}" ] || open "$DEST"
