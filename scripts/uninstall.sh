#!/bin/zsh
set -euo pipefail

LABEL="com.local.turboguard"

say(){ printf '\n==> %s\n' "$*"; }

say "请求管理员权限"
sudo -v

say "停止并删除 LaunchDaemon"
sudo /bin/launchctl bootout "system/${LABEL}" >/dev/null 2>&1 || true
sudo /bin/rm -f "/Library/LaunchDaemons/${LABEL}.plist" /usr/local/sbin/turboguard-daemon

say "关闭并删除菜单栏 App"
/usr/bin/pkill -f 'TurboGuard.app/Contents/MacOS/TurboGuard' 2>/dev/null || true
/bin/rm -rf /Applications/TurboGuard.app

echo "已卸载 TurboGuard。"
echo "  - 没有删除 KEXT 与 Turbo Boost Switcher.app"
echo "  - 如需立即恢复睿频: sudo kmutil unload -b com.rugarciap.DisableTurboBoost"
echo "  - 用户配置保留在 ~/Library/Application Support/TurboGuard/"
