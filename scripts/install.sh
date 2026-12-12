#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
LABEL="com.local.turboguard"
DAEMON_SRC="$ROOT/Daemon/turboguard-daemon.sh"
DAEMON_DST="/usr/local/sbin/turboguard-daemon"
PLIST_SRC="$ROOT/Daemon/com.local.turboguard.plist"
PLIST_DST="/Library/LaunchDaemons/${LABEL}.plist"
USER_HOME="$HOME"
USER_UID="$(id -u)"

say(){ printf '\n==> %s\n' "$*"; }
die(){ printf '\n错误: %s\n' "$*" >&2; exit 1; }

[[ "$(uname -s)" == "Darwin" ]] || die "仅支持 macOS"
/usr/sbin/sysctl -n machdep.cpu.brand_string 2>/dev/null | /usr/bin/grep -qi intel || die "此方案仅适用于 Intel Mac"

say "请求管理员权限"
sudo -v

say "生成 daemon（注入用户路径）"
tmp="$(mktemp)"
sed -e "s|__USER_HOME__|$USER_HOME|g" -e "s|__USER_UID__|$USER_UID|g" "$DAEMON_SRC" > "$tmp"
sudo /usr/bin/install -o root -g wheel -m 0755 "$tmp" "$DAEMON_DST"
rm -f "$tmp"

say "安装 LaunchDaemon plist"
sudo /usr/bin/install -o root -g wheel -m 0644 "$PLIST_SRC" "$PLIST_DST"

say "准备配置与日志"
SUPPORT="$USER_HOME/Library/Application Support/TurboGuard"
mkdir -p "$SUPPORT/ipc"
[[ -f "$SUPPORT/config" ]] || /usr/bin/printf 'AUTO_DISABLE=1\n' > "$SUPPORT/config"
sudo /usr/bin/touch /var/log/turboguard.log /var/log/turboguard-error.log
sudo /usr/sbin/chown root:wheel /var/log/turboguard.log /var/log/turboguard-error.log
sudo /bin/chmod 0644 /var/log/turboguard.log /var/log/turboguard-error.log

say "接管旧的 tbs-boot-wake-update 方案（如果存在）"
sudo /bin/launchctl bootout "system/${LABEL}" >/dev/null 2>&1 || true
# 先停旧 daemon，再把旧 plist 改名禁用，防止下次开机两套 daemon 同时操作 KEXT
sudo /bin/launchctl bootout "system/com.local.disable-turbo-boost" >/dev/null 2>&1 || true
OLD_PLIST="/Library/LaunchDaemons/com.local.disable-turbo-boost.plist"
if [[ -f "$OLD_PLIST" ]]; then
  sudo /bin/mv "$OLD_PLIST" "${OLD_PLIST}.disabled"
  echo "  旧 plist 已改名为 .disabled（未删除，可随时还原）"
fi
OLD_DAEMON="/usr/local/sbin/disable-turbo-boost-boot"
if [[ -f "$OLD_DAEMON" ]]; then
  sudo /bin/mv "$OLD_DAEMON" "${OLD_DAEMON}.disabled"
  echo "  旧 daemon 脚本已改名为 .disabled"
fi

say "加载 LaunchDaemon"
sudo /bin/launchctl bootstrap system "$PLIST_DST"
/bin/sleep 1
sudo /bin/launchctl print "system/${LABEL}" >/dev/null 2>&1 || die "LaunchDaemon 加载失败"

say "安装菜单栏 App 到 /Applications（Launchpad 可见）"
APP_SRC="$ROOT/build/TurboGuard.app"
[[ -d "$APP_SRC" ]] || die "找不到 $APP_SRC，请先运行 build.sh"
/bin/rm -rf /Applications/TurboGuard.app
/bin/cp -R "$APP_SRC" /Applications/TurboGuard.app

cat <<EOF

安装完成。
  - daemon 与配置: $SUPPORT/config
  - 菜单栏 App: /Applications/TurboGuard.app（从 Launchpad 打开）
  - 日志: /var/log/turboguard.log

下一步：
  1. 从 Launchpad 打开 TurboGuard，菜单栏出现图标
  2. 关闭 Turbo Boost Switcher 的 "Open at Login"，避免两套机制冲突
  3. 菜单栏图标：闪电=睿频开启，闪电带斜杠=睿频已禁用
EOF
