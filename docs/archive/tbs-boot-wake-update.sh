#!/bin/zsh
set -euo pipefail

LABEL="com.local.disable-turbo-boost"
KEXT_ID="com.rugarciap.DisableTurboBoost"
DAEMON_SCRIPT="/usr/local/sbin/disable-turbo-boost-boot"
PLIST="/Library/LaunchDaemons/${LABEL}.plist"
LOG="/var/log/disable-turbo-boost.log"
ERRLOG="/var/log/disable-turbo-boost-error.log"
BOOT_DELAY=120
WAKE_DELAY=20
POLL_INTERVAL=10
USER_UID="$(id -u)"
OLD_AGENT="$HOME/Library/LaunchAgents/com.local.tbs-root.plist"
OLD_SUDOERS="/etc/sudoers.d/turboboost-switcher"
OLD_WRAPPER="/usr/local/sbin/tbs-root-launch"
OLD_ROOT_COPY="/Library/Application Support/TBSRoot"

say(){ printf '\n==> %s\n' "$*"; }
die(){ printf '\n错误: %s\n' "$*" >&2; exit 1; }

need_macos_intel(){
  [[ "$(uname -s)" == "Darwin" ]] || die "只能在 macOS 上使用。"
  local cpu
  cpu="$(/usr/sbin/sysctl -n machdep.cpu.brand_string 2>/dev/null || true)"
  [[ -n "$cpu" ]] || die "没有检测到 Intel CPU；此方案仅适用于 Intel Mac。"
  printf 'CPU: %s\n' "$cpu"
}

kext_is_loaded(){
  /usr/bin/kmutil showloaded 2>/dev/null | /usr/bin/grep -Fq "$KEXT_ID"
}

find_staged_kext(){
  /usr/bin/find /Library/StagedExtensions /private/var/db/KernelExtensionManagement \
    -type d -name 'DisableTurboBoost*.kext' -print 2>/dev/null | /usr/bin/head -n 5 || true
}

make_daemon_script(){
  local tmp
  tmp="$(mktemp)"
  cat > "$tmp" <<EOF
#!/bin/zsh
set -u
KEXT_ID="${KEXT_ID}"
BOOT_DELAY=${BOOT_DELAY}
WAKE_DELAY=${WAKE_DELAY}
POLL_INTERVAL=${POLL_INTERVAL}
LOG="${LOG}"
ERRLOG="${ERRLOG}"

log(){ /bin/echo "\$(/bin/date '+%Y-%m-%d %H:%M:%S')  \$*" >> "\$LOG"; }
err(){ /bin/echo "\$(/bin/date '+%Y-%m-%d %H:%M:%S')  \$*" >> "\$ERRLOG"; }
loaded(){ /usr/bin/kmutil showloaded 2>/dev/null | /usr/bin/grep -Fq "\$KEXT_ID"; }

wake_marker(){
  local marker
  marker="\$(/usr/sbin/sysctl -n kern.waketime 2>/dev/null || true)"
  if [[ -n "\$marker" ]]; then
    /bin/echo "sysctl:\$marker"
    return 0
  fi
  marker="\$(/usr/bin/pmset -g log 2>/dev/null | /usr/bin/grep -E ' Wake | DarkWake ' | /usr/bin/tail -n 1 | /usr/bin/cksum | /usr/bin/awk '{print \$1 ":" \$2}' || true)"
  /bin/echo "pmset:\$marker"
}

reload_kext(){
  local reason="\${1:-unknown}"
  local attempt=1
  log "re-disable requested: \$reason"
  if loaded; then
    if /usr/bin/kmutil unload -b "\$KEXT_ID" >>"\$LOG" 2>>"\$ERRLOG"; then
      log "KEXT unloaded"
    else
      err "KEXT unload returned non-zero; continuing"
    fi
    /bin/sleep 2
  fi
  while (( attempt <= 10 )); do
    if /usr/bin/kmutil load -b "\$KEXT_ID" >>"\$LOG" 2>>"\$ERRLOG"; then
      /bin/sleep 1
      if loaded; then
        log "KEXT loaded successfully (attempt \$attempt)"
        return 0
      fi
    fi
    err "load attempt \$attempt failed"
    attempt=\$((attempt + 1))
    /bin/sleep 2
  done
  err "FAILED to load \$KEXT_ID after 10 attempts"
  return 1
}

LAST_WAKE="\$(wake_marker)"
log "daemon started"
log "initial wake marker: \$LAST_WAKE"
log "waiting \$BOOT_DELAY seconds for boot CPU power-management initialization"
/bin/sleep "\$BOOT_DELAY"
reload_kext "boot + \$BOOT_DELAY sec" || true
LAST_WAKE="\$(wake_marker)"
log "wake watcher active; marker: \$LAST_WAKE"

while true; do
  /bin/sleep "\$POLL_INTERVAL"
  CURRENT_WAKE="\$(wake_marker)"
  if [[ -n "\$CURRENT_WAKE" && "\$CURRENT_WAKE" != "pmset:" && "\$CURRENT_WAKE" != "\$LAST_WAKE" ]]; then
    log "wake detected: \$LAST_WAKE -> \$CURRENT_WAKE"
    LAST_WAKE="\$CURRENT_WAKE"
    /bin/sleep "\$WAKE_DELAY"
    reload_kext "wake + \$WAKE_DELAY sec" || true
    LAST_WAKE="\$(wake_marker)"
    log "wake marker resynced: \$LAST_WAKE"
  fi
done
EOF
  sudo /usr/bin/install -o root -g wheel -m 0755 "$tmp" "$DAEMON_SCRIPT"
  rm -f "$tmp"
}

make_plist(){
  local tmp
  tmp="$(mktemp)"
  cat > "$tmp" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>${LABEL}</string>
  <key>ProgramArguments</key>
  <array><string>${DAEMON_SCRIPT}</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ProcessType</key><string>Background</string>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>StandardOutPath</key><string>${LOG}</string>
  <key>StandardErrorPath</key><string>${ERRLOG}</string>
</dict>
</plist>
EOF
  /usr/bin/plutil -lint "$tmp" >/dev/null
  sudo /usr/bin/install -o root -g wheel -m 0644 "$tmp" "$PLIST"
  rm -f "$tmp"
}

cleanup_old_login_solution(){
  if [[ -f "$OLD_AGENT" ]]; then
    say "禁用旧的登录后 TBS LaunchAgent"
    /bin/launchctl bootout "gui/${USER_UID}" "$OLD_AGENT" >/dev/null 2>&1 || true
    /bin/mv "$OLD_AGENT" "${OLD_AGENT}.disabled" 2>/dev/null || true
  fi
  if [[ -f "$OLD_SUDOERS" || -x "$OLD_WRAPPER" || -d "$OLD_ROOT_COPY" ]]; then
    say "清理旧的 NOPASSWD / root GUI 启动方案"
    sudo /bin/rm -f "$OLD_SUDOERS" "$OLD_WRAPPER"
    sudo /bin/rm -rf "$OLD_ROOT_COPY"
  fi
}

install_all(){
  need_macos_intel
  say "检查 DisableTurboBoost KEXT"
  local found
  found="$(find_staged_kext)"
  if [[ -z "$found" ]] && ! kext_is_loaded; then
    die "没有找到已 staged/loaded 的 ${KEXT_ID}。请先用 Turbo Boost Switcher 成功关闭一次睿频。"
  fi
  [[ -n "$found" ]] && printf '%s\n' "$found"

  say "请求管理员权限"
  sudo -v
  say "停止旧的系统服务（如果存在）"
  sudo /bin/launchctl bootout "system/${LABEL}" >/dev/null 2>&1 || true
  cleanup_old_login_solution
  say "写入新的开机 + 唤醒后台 daemon"
  make_daemon_script
  make_plist
  sudo /usr/bin/touch "$LOG" "$ERRLOG"
  sudo /usr/sbin/chown root:wheel "$LOG" "$ERRLOG"
  sudo /bin/chmod 0644 "$LOG" "$ERRLOG"
  say "加载 LaunchDaemon"
  sudo /bin/launchctl bootstrap system "$PLIST"
  /bin/sleep 1
  sudo /bin/launchctl print "system/${LABEL}" >/dev/null 2>&1 || die "LaunchDaemon 没有成功加载。"

  cat <<EOF

更新完成。

工作方式：
  开机 -> 等 ${BOOT_DELAY}s -> unload/load KEXT -> 禁用 Turbo Boost
  睡眠唤醒 -> 检测 wake time 变化 -> 等 ${WAKE_DELAY}s -> unload/load KEXT

请关闭 Turbo Boost Switcher 自己的 “Open at Login”，避免两套机制同时控制。

立即测试：  $0 test
查看状态：  $0 status
查看日志：  $0 logs
卸载：      $0 uninstall
EOF
}

force_test(){
  need_macos_intel
  sudo -v
  say "立即执行 unload -> load"
  if kext_is_loaded; then
    sudo /usr/bin/kmutil unload -b "$KEXT_ID"
    /bin/sleep 2
  fi
  sudo /usr/bin/kmutil load -b "$KEXT_ID"
  /bin/sleep 1
  if kext_is_loaded; then
    echo "成功：${KEXT_ID} 已重新加载。"
    /usr/bin/kmutil showloaded 2>/dev/null | /usr/bin/grep -F "$KEXT_ID" || true
  else
    die "KEXT 没有成功加载。"
  fi
}

show_status(){
  echo "=== CPU ==="
  /usr/sbin/sysctl -n machdep.cpu.brand_string 2>/dev/null || true
  echo "\n=== LaunchDaemon ==="
  sudo /bin/launchctl print "system/${LABEL}" 2>/dev/null | /usr/bin/grep -E 'state =|pid =|last exit code' || echo "未加载"
  echo "\n=== KEXT ==="
  /usr/bin/kmutil showloaded 2>/dev/null | /usr/bin/grep -F "$KEXT_ID" || echo "当前未加载"
  echo "\n=== Wake marker ==="
  /usr/sbin/sysctl -n kern.waketime 2>/dev/null || echo "kern.waketime 不可用，将使用 pmset fallback"
  echo "\n=== Files ==="
  [[ -x "$DAEMON_SCRIPT" ]] && echo "OK  $DAEMON_SCRIPT" || echo "--  $DAEMON_SCRIPT"
  [[ -f "$PLIST" ]] && echo "OK  $PLIST" || echo "--  $PLIST"
}

show_logs(){
  echo "=== $LOG ==="
  sudo /usr/bin/tail -n 80 "$LOG" 2>/dev/null || true
  echo "\n=== $ERRLOG ==="
  sudo /usr/bin/tail -n 80 "$ERRLOG" 2>/dev/null || true
}

uninstall_all(){
  say "请求管理员权限"
  sudo -v
  say "停止并删除 LaunchDaemon"
  sudo /bin/launchctl bootout "system/${LABEL}" >/dev/null 2>&1 || true
  sudo /bin/rm -f "$PLIST" "$DAEMON_SCRIPT"
  echo "已删除自动开机/唤醒配置；没有删除 KEXT 或 Turbo Boost Switcher.app。"
  echo "如需立即恢复睿频：sudo kmutil unload -b ${KEXT_ID}"
}

case "${1:-install}" in
  install|update) install_all ;;
  test) force_test ;;
  status) show_status ;;
  logs) show_logs ;;
  uninstall) uninstall_all ;;
  *) echo "用法: $0 [install|update|test|status|logs|uninstall]"; exit 2 ;;
esac