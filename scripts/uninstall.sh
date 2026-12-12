#!/bin/zsh
set -euo pipefail

LABEL="com.local.turboguard"

say(){ printf '\n==> %s\n' "$*"; }

say "请求管理员权限"
sudo -v

say "停止并删除 LaunchDaemon"
sudo /bin/launchctl bootout "system/${LABEL}" >/dev/null 2>&1 || true
sudo /bin/rm -f "/Library/LaunchDaemons/${LABEL}.plist" /usr/local/sbin/turboguard-daemon

echo "已卸载 TurboGuard daemon。"
echo "  - 没有删除 KEXT 与 Turbo Boost Switcher.app"
echo "  - 如需立即恢复睿频: sudo kmutil unload -b com.rugarciap.DisableTurboBoost"
echo "  - 用户配置保留在 ~/Library/Application Support/TurboGuard/"
