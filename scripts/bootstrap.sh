#!/bin/zsh
# TurboGuard 一句话安装入口
# (tg_bootstrap=$(/usr/bin/curl -fsSL --max-time 60 https://raw.githubusercontent.com/HearyShen/TurboGuard/main/scripts/bootstrap.sh) && [[ -n "$tg_bootstrap" ]] && /bin/zsh -c "$tg_bootstrap")
# 只做一件事：从 GitHub Release 下载 turboguard CLI 到临时目录，交给它完成安装。
# 全程不留源码目录（不需要 ~/.local/share/TurboGuard）。
set -euo pipefail

CLI_URL="https://github.com/HearyShen/TurboGuard/releases/latest/download/turboguard"
CLI_DST="/usr/local/bin/turboguard"

say(){ printf '\n==> %s\n' "$*"; }
die(){ printf '\n错误: %s\n' "$*" >&2; exit 1; }

[[ "$(uname -s)" == "Darwin" ]] || die "仅支持 macOS"
/usr/sbin/sysctl -n machdep.cpu.brand_string 2>/dev/null | /usr/bin/grep -qi intel || die "此方案仅适用于 Intel Mac"

TMP="$(mktemp -d)"
trap '/bin/rm -rf "$TMP"' EXIT

# 与 CLI 的 installationSnapshot 一致。下载前记录目录项身份，传给安装器在取锁后复核。
installation_snapshot(){
  local target identity
  local -a components
  for target in "$CLI_DST" "/Applications/TurboGuard.app" \
      "/usr/local/sbin/turboguard-daemon" "/Library/LaunchDaemons/com.local.turboguard.plist"; do
    if [[ -e "$target" || -L "$target" ]]; then
      identity="$(LC_ALL=C /usr/bin/stat -f '%d:%i:%.9FB' "$target")" || return 1
      components+=("${identity%.*}:$((10#${identity##*.}))")
    else
      components+=("-")
    fi
  done
  /usr/bin/printf '%s\n' "${(j:,:)components}"
}

before="$(installation_snapshot)" || die "无法读取当前安装状态"
say "下载 turboguard CLI"
if ! /usr/bin/curl -fsSL --max-time 60 "$CLI_URL" -o "$TMP/turboguard"; then
  die "下载 CLI 失败，请检查网络或 Release 是否存在"
fi
/usr/bin/file "$TMP/turboguard" 2>/dev/null | /usr/bin/grep -qi "Mach-O" || die "下载内容不是可执行文件"
/bin/chmod +x "$TMP/turboguard"
/usr/bin/xattr -dr com.apple.quarantine "$TMP/turboguard" 2>/dev/null || true

[[ "$(installation_snapshot)" == "$before" ]] || die "下载期间安装已发生变化，请重新确认"
say "请求管理员权限"
# 在 bootstrap 层先预热 sudo 凭证（此时脚本仍能访问 /dev/tty），
# 这样后续 CLI 子进程里的 sudo 都落在缓存期内，避免管道下读不到密码而卡住。
sudo -v || die "未能获取管理员权限"

say "安装整套（CLI 会自行下载 App）"
TURBOGUARD_UPGRADE_BASE="$before" "$TMP/turboguard" install

say "清理已完成，本机不保留任何源码目录"
if [[ -d "$HOME/.local/share/TurboGuard" ]]; then
  echo "提示: 发现旧版残留目录 ~/.local/share/TurboGuard，可手动删除（不再使用）"
fi
