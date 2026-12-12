#!/bin/zsh
# TurboGuard root daemon
# install.sh 会把 __USER_HOME__ / __USER_UID__ 替换后安装到 /usr/local/sbin
set -u

KEXT_ID="com.rugarciap.DisableTurboBoost"
USER_HOME="__USER_HOME__"
USER_UID="__USER_UID__"
SUPPORT="$USER_HOME/Library/Application Support/TurboGuard"
IPC_DIR="$SUPPORT/ipc"
CONFIG="$SUPPORT/config"
COMMAND_FILE="$IPC_DIR/command"
RESULT_FILE="$IPC_DIR/result"
STATE_FILE="$IPC_DIR/state"
LOG="/var/log/turboguard.log"
ERRLOG="/var/log/turboguard-error.log"

BOOT_DELAY=120
WAKE_DELAY=20
POLL_INTERVAL=10
CMD_INTERVAL=5
AUTO_DISABLE=1

log(){ /bin/echo "$(/bin/date '+%Y-%m-%d %H:%M:%S')  $*" >> "$LOG"; }
err(){ /bin/echo "$(/bin/date '+%Y-%m-%d %H:%M:%S')  $*" >> "$ERRLOG"; }
loaded(){ /usr/bin/kmutil showloaded 2>/dev/null | /usr/bin/grep -Fq "$KEXT_ID"; }

read_config(){
  AUTO_DISABLE=1
  [[ -f "$CONFIG" ]] || return 0
  local line k v old_boot=1 old_wake=1
  while IFS= read -r line; do
    k="${line%%=*}"; v="${line#*=}"
    [[ "$k" == "AUTO_DISABLE" ]] && AUTO_DISABLE="$v"
    [[ "$k" == "AUTO_BOOT" ]] && old_boot="$v"
    [[ "$k" == "AUTO_WAKE" ]] && old_wake="$v"
  done < "$CONFIG"
  # 兼容旧格式：只有 AUTO_DISABLE 缺失、且旧的 boot/wake 两个都为 0 时，才视为关闭
  if ! /usr/bin/grep -q '^AUTO_DISABLE=' "$CONFIG" 2>/dev/null; then
    [[ "$old_boot" == "0" && "$old_wake" == "0" ]] && AUTO_DISABLE=0 || AUTO_DISABLE=1
  fi
}

write_config(){
  /usr/bin/printf 'AUTO_DISABLE=%s\n' "$AUTO_DISABLE" > "$CONFIG"
  /usr/sbin/chown "$USER_UID" "$CONFIG" 2>/dev/null || true
}

# 通告 KEXT 状态给菜单栏 App：原地覆盖写（不能 mv 替换，否则 inode 变了监听失效）
# App 用 DispatchSource 监听这个文件的写事件，收到后才刷新图标 —— 零轮询
write_state(){
  local val="off"
  loaded && val="on"
  /usr/bin/printf 'kext=%s\n' "$val" > "$STATE_FILE"
  /usr/sbin/chown "$USER_UID" "$STATE_FILE" 2>/dev/null || true
}

wake_marker(){
  local marker
  marker="$(/usr/sbin/sysctl -n kern.waketime 2>/dev/null || true)"
  if [[ -n "$marker" ]]; then
    /bin/echo "sysctl:$marker"
    return 0
  fi
  marker="$(/usr/bin/pmset -g log 2>/dev/null | /usr/bin/grep -E ' Wake | DarkWake ' | /usr/bin/tail -n 1 | /usr/bin/cksum | /usr/bin/awk '{print $1 ":" $2}' || true)"
  /bin/echo "pmset:$marker"
}

load_kext(){
  /usr/bin/kmutil load -b "$KEXT_ID" >>"$LOG" 2>>"$ERRLOG"
  /bin/sleep 1
  loaded
}

unload_kext(){
  loaded || return 0
  /usr/bin/kmutil unload -b "$KEXT_ID" >>"$LOG" 2>>"$ERRLOG"
  /bin/sleep 1
  ! loaded
}

# 卸载并重载 KEXT：这是禁用睿频的实际动作
reload_kext(){
  local reason="$1" attempt=1
  log "re-disable: $reason"
  unload_kext || err "unload failed, continuing"
  while (( attempt <= 10 )); do
    if load_kext; then
      log "KEXT loaded (attempt $attempt)"
      write_state
      return 0
    fi
    err "load attempt $attempt failed"
    attempt=$((attempt + 1))
    /bin/sleep 2
  done
  err "FAILED after 10 attempts"
  return 1
}

respond(){
  local id="$1" ok="$2" msg="$3" tmp="$RESULT_FILE.tmp.$1"
  /usr/bin/printf 'id=%s\nok=%s\nmessage=%s\n' "$id" "$ok" "$msg" > "$tmp"
  /bin/mv -f "$tmp" "$RESULT_FILE"
  /usr/sbin/chown "$USER_UID" "$RESULT_FILE" 2>/dev/null || true
}

LAST_CMD_ID=""
handle_command(){
  [[ -f "$COMMAND_FILE" ]] || return 0
  local raw id cmd arg ok=true msg="" val
  raw="$(/bin/cat "$COMMAND_FILE" 2>/dev/null || true)"
  /bin/rm -f "$COMMAND_FILE"
  [[ -z "$raw" ]] && return 0
  id="$(/bin/echo "$raw" | /usr/bin/grep '^id=' | /usr/bin/cut -d= -f2)"
  cmd="$(/bin/echo "$raw" | /usr/bin/grep '^cmd=' | /usr/bin/cut -d= -f2-)"
  [[ -z "$id" || "$id" == "$LAST_CMD_ID" ]] && return 0
  LAST_CMD_ID="$id"
  arg="${cmd#* }"
  cmd="${cmd%% *}"
  log "command #$id: $cmd $arg"
  read_config
  case "$cmd" in
    status)
      val="off"; loaded && val="on"
      msg="kext=$val auto=$AUTO_DISABLE"
      ;;
    disable|reload)
      if reload_kext "cmd:$cmd"; then msg="睿频已禁用"; else ok=false; msg="禁用失败"; fi
      ;;
    enable)
      if unload_kext; then write_state; msg="睿频已恢复"; else ok=false; msg="恢复失败"; fi
      ;;
    set-auto|set-autoboot|set-autowake)
      # set-autoboot/set-autowake 为旧命令别名，兼容旧版 App
      [[ "$arg" == "on" ]] && val=1 || val=0
      AUTO_DISABLE="$val"; write_config
      # 触发 state 写事件，让菜单栏 App 重新读取 config 同步开关显示
      # （App 监听 ipc/state；只改 config 它收不到通知）
      write_state
      msg="自动禁用=$([[ "$AUTO_DISABLE" == 1 ]] && echo 开 || echo 关)"
      ;;
    *) ok=false; msg="未知命令: $cmd" ;;
  esac
  respond "$id" "$ok" "$msg"
}

read_config
log "daemon started"
/bin/mkdir -p "$IPC_DIR"
# 启动即写一次 state，避免刚安装/刚开机、120s 重载还没发生时 state 为空，
# 导致菜单栏 App 与 CLI status 显示"未知"。
write_state

if [[ "$AUTO_DISABLE" == "1" ]]; then
  BOOT_TICKS=$((BOOT_DELAY / CMD_INTERVAL))
  log "boot reload scheduled in ${BOOT_DELAY}s"
else
  BOOT_TICKS=0
  log "auto-disable off, skip boot reload"
fi

LAST_WAKE="$(wake_marker)"
log "watcher active, marker=$LAST_WAKE"

WAKE_TICKS=$((POLL_INTERVAL / CMD_INTERVAL))
TICK=0
PENDING_WAKE=0
WAKE_FIRE=0

while true; do
  handle_command
  /bin/sleep "$CMD_INTERVAL"
  TICK=$((TICK + 1))

  if (( TICK == BOOT_TICKS )); then
    reload_kext "boot" || true
    read_config
    LAST_WAKE="$(wake_marker)"
  fi

  if (( PENDING_WAKE == 1 && TICK >= WAKE_FIRE )); then
    PENDING_WAKE=0
    read_config
    if [[ "$AUTO_DISABLE" == "1" ]]; then
      reload_kext "wake" || true
    else
      log "auto-disable off, skip wake reload"
    fi
    LAST_WAKE="$(wake_marker)"
  fi

  if (( WAKE_TICKS > 0 && TICK % WAKE_TICKS == 0 )); then
    CUR="$(wake_marker)"
    if [[ -n "$CUR" && "$CUR" != "pmset:" && "$CUR" != "$LAST_WAKE" ]]; then
      log "wake detected: $LAST_WAKE -> $CUR"
      LAST_WAKE="$CUR"
      PENDING_WAKE=1
      WAKE_FIRE=$((TICK + WAKE_DELAY / CMD_INTERVAL))
    fi
  fi
done
