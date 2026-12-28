#!/bin/zsh
# TurboGuard root daemon
# install（CLI）会把 __USER_HOME__ / __USER_UID__ 替换后安装到 /usr/local/sbin
#
# 安全边界：
#   - 用户目录（$USER_SUPPORT/ipc）只是「命令投递箱」：root 只读，校验属主/类型/文件名后删除，
#     绝不向用户可写目录写任何文件（防 symlink、路径穿越与 chown 提权）
#   - root 产出的 state / result-<id> / config 一律写在 root 拥有、0755 的 $ROOT_SUPPORT 下，用户只读
#   - 命令文件名 cmd-<id> 必须与内容 id 一致且为纯数字；回执按 id 隔离，避免串号与陈旧回执
set -u

KEXT_ID="com.rugarciap.DisableTurboBoost"
USER_HOME="__USER_HOME__"
USER_UID="__USER_UID__"
USER_SUPPORT="$USER_HOME/Library/Application Support/TurboGuard"
USER_IPC="$USER_SUPPORT/ipc"
ROOT_SUPPORT="/Library/Application Support/TurboGuard"
ROOT_IPC="$ROOT_SUPPORT/ipc"
CONFIG="$ROOT_SUPPORT/config"
LEGACY_CONFIG="$USER_SUPPORT/config"
STATE_FILE="$ROOT_IPC/state"
LOG="/var/log/turboguard.log"
ERRLOG="/var/log/turboguard-error.log"

BOOT_DELAY=120
WAKE_DELAY=20
POLL_INTERVAL=10
CMD_INTERVAL=5
MAX_LOAD_ATTEMPTS=6
AUTO_DISABLE=1
KEXT_STATE=unknown
# 日志自维护上限：写入前超过触发阈值就原地裁剪，inode 不变（launchd stdio fd 不失效）
LOG_MAX_LINES=500
LOG_TRIM_THRESHOLD=600
LOG_MAX_BYTES=262144
ERRLOG_MAX_LINES=200
ERRLOG_TRIM_THRESHOLD=240
ERRLOG_MAX_BYTES=131072

# 把日志裁剪到最近 max_lines 行 / 不超过 max_bytes；先写同目录临时文件，再 cat 原地覆盖
# 失败时放弃裁剪（日志问题不阻塞主流程），结束后一定删除临时文件
trim_log(){
  setopt localoptions pipefail
  local f="$1" max_lines="$2" trigger="$3" max_bytes="$4"
  [[ -f "$f" ]] || return 0
  local lines bytes tmp="${f}.trim.$$" tmp2="${f}.trim2.$$"
  lines="$(/usr/bin/wc -l < "$f" 2>/dev/null || true)"
  bytes="$(/usr/bin/stat -f '%z' "$f" 2>/dev/null || true)"
  lines="${lines//[^0-9]/}"
  bytes="${bytes//[^0-9]/}"
  [[ -n "$lines" ]] || lines=0
  [[ -n "$bytes" ]] || bytes=0
  (( lines > trigger || bytes > max_bytes )) || return 0
  if ! /usr/bin/tail -n "$max_lines" "$f" > "$tmp" 2>/dev/null; then
    /bin/rm -f "$tmp" 2>/dev/null || true
    return 0
  fi
  local kept
  kept="$(/usr/bin/stat -f '%z' "$tmp" 2>/dev/null || true)"
  kept="${kept//[^0-9]/}"
  [[ -n "$kept" ]] || kept=0
  if (( kept > max_bytes )); then
    # 按字节取后缀可能切到 UTF-8 字符中间，跳过开头的续字节。
    if ! /usr/bin/tail -c "$(( max_bytes / 2 ))" "$tmp" | LC_ALL=C /usr/bin/sed $'1s/^[\x80-\xbf]*//' > "$tmp2"; then
      /bin/rm -f "$tmp" "$tmp2"
      return 0
    fi
    /bin/cat "$tmp2" > "$f" 2>/dev/null || true
  else
    /bin/cat "$tmp" > "$f" 2>/dev/null || true
  fi
  /bin/rm -f "$tmp" "$tmp2" 2>/dev/null || true
  return 0
}

# 启动时清掉上次异常中断留下的裁剪临时文件并先修一遍已有超大日志
cleanup_log_temps(){
  /bin/rm -f "$LOG".trim.*(N) "$LOG".trim2.*(N) "$ERRLOG".trim.*(N) "$ERRLOG".trim2.*(N) 2>/dev/null || true
}
maintain_logs(){
  trim_log "$LOG" "$LOG_MAX_LINES" "$LOG_TRIM_THRESHOLD" "$LOG_MAX_BYTES"
  trim_log "$ERRLOG" "$ERRLOG_MAX_LINES" "$ERRLOG_TRIM_THRESHOLD" "$ERRLOG_MAX_BYTES"
}

log(){
  trim_log "$LOG" "$LOG_MAX_LINES" "$LOG_TRIM_THRESHOLD" "$LOG_MAX_BYTES"
  /bin/echo "$(/bin/date '+%Y-%m-%d %H:%M:%S')  $*" >> "$LOG"
}
err(){
  trim_log "$ERRLOG" "$ERRLOG_MAX_LINES" "$ERRLOG_TRIM_THRESHOLD" "$ERRLOG_MAX_BYTES"
  /bin/echo "$(/bin/date '+%Y-%m-%d %H:%M:%S')  $*" >> "$ERRLOG"
}

# 只有查询成功且列表中缺少目标扩展时，才能确认已卸载。
read_kext(){
  local extensions
  if ! extensions="$(/usr/bin/kmutil showloaded 2>/dev/null)"; then
    KEXT_STATE=unknown
    err "kmutil showloaded failed"
  elif [[ "$extensions" == *"$KEXT_ID"* ]]; then
    KEXT_STATE=on
  else
    KEXT_STATE=off
  fi
}

ensure_dirs(){
  # 正常情况下由 CLI install 以 root:wheel 0755 创建；这里兜底并校正权限
  /bin/mkdir -p "$ROOT_IPC" 2>/dev/null || true
  /bin/chmod 0755 "$ROOT_SUPPORT" "$ROOT_IPC" 2>/dev/null || true
}

read_config(){
  # 仅读取 root 拥有的 $CONFIG。兼容旧格式 AUTO_BOOT/AUTO_WAKE：
  # 两者都为 1 才算开（与 CLI/Core.swift、App 的语义一致）。
  AUTO_DISABLE=1
  [[ -f "$CONFIG" ]] || return 0
  local line k v old_boot=1 old_wake=1 have_d=0
  while IFS= read -r line; do
    k="${line%%=*}"; v="${line#*=}"
    case "$k" in
      AUTO_DISABLE) AUTO_DISABLE="$v"; have_d=1 ;;
      AUTO_BOOT)    old_boot="$v" ;;
      AUTO_WAKE)    old_wake="$v" ;;
    esac
  done < "$CONFIG"
  if (( have_d )); then
    [[ "$AUTO_DISABLE" == "1" ]] || AUTO_DISABLE=0
  else
    [[ "$old_boot" == "1" && "$old_wake" == "1" ]] && AUTO_DISABLE=1 || AUTO_DISABLE=0
  fi
}

write_config(){
  local value="$1" tmp
  # 先在配置同目录写完再替换，失败时保留上次的有效配置。
  if [[ -e "$CONFIG" && ( ! -f "$CONFIG" || ! -w "$CONFIG" ) ]]; then
    return 1
  fi
  tmp="$(/usr/bin/mktemp "$CONFIG.XXXXXX")" || return 1
  if /usr/bin/printf 'AUTO_DISABLE=%s\n' "$value" > "$tmp" &&
     /bin/chmod 0644 "$tmp" && /bin/mv -f "$tmp" "$CONFIG"; then
    AUTO_DISABLE="$value"
    return 0
  fi
  /bin/rm -f "$tmp"
  return 1
}

# 旧版把 config 放在用户目录；升级后首次启动时迁移到 root 目录。
# 只接受「属主为安装用户、非符号链接、体积很小」的普通文件，内容只解析布尔值再重写。
migrate_legacy_config(){
  [[ -f "$CONFIG" ]] && return 0
  [[ -f "$LEGACY_CONFIG" && ! -L "$LEGACY_CONFIG" ]] || return 0
  local owner size
  owner="$(/usr/bin/stat -f '%u' "$LEGACY_CONFIG" 2>/dev/null || true)"
  size="$(/usr/bin/stat -f '%z' "$LEGACY_CONFIG" 2>/dev/null || true)"
  [[ "$owner" == "$USER_UID" ]] || return 0
  [[ "$size" == <-> ]] && (( size <= 256 )) || return 0
  local line k v val=1 have_d=0 old_boot=1 old_wake=1
  while IFS= read -r line; do
    k="${line%%=*}"; v="${line#*=}"
    case "$k" in
      AUTO_DISABLE) val="$v"; have_d=1 ;;
      AUTO_BOOT)    old_boot="$v" ;;
      AUTO_WAKE)    old_wake="$v" ;;
    esac
  done < "$LEGACY_CONFIG"
  if (( have_d )); then
    [[ "$val" == "1" ]] && AUTO_DISABLE=1 || AUTO_DISABLE=0
  else
    [[ "$old_boot" == "1" && "$old_wake" == "1" ]] && AUTO_DISABLE=1 || AUTO_DISABLE=0
  fi
  if write_config "$AUTO_DISABLE"; then
    log "migrated legacy config -> $CONFIG (AUTO_DISABLE=$AUTO_DISABLE)"
  else
    err "failed to migrate legacy config to $CONFIG"
  fi
}

# 通告 KEXT 状态给菜单栏 App：原地覆盖写（保留 inode，App 的 DispatchSource 监听才持续有效）
write_state(){
  /usr/bin/printf 'kext=%s\n' "$KEXT_STATE" > "$STATE_FILE"
  /bin/chmod 0644 "$STATE_FILE" 2>/dev/null || true
}

refresh_state(){
  read_kext
  write_state
}

wake_marker(){
  local marker sec
  marker="$(/usr/sbin/sysctl -n kern.waketime 2>/dev/null || true)"
  if [[ -n "$marker" ]]; then
    if [[ "$marker" == <-> ]]; then
      /bin/echo "sysctl:$marker"
      return 0
    fi
    if [[ "$marker" == *"sec ="* ]]; then
      sec="${marker#*sec = }"
      sec="${sec%%[!0-9]*}"
      if [[ "$sec" == <-> ]]; then
        /bin/echo "sysctl:$sec"
        return 0
      fi
    fi
  fi
  # 兜底：从 pmset 日志取最后一次 Wake/DarkWake 指纹（仅在拿不到 kern.waketime 时启用）
  marker="$(/usr/bin/pmset -g log 2>/dev/null | /usr/bin/grep -E ' Wake | DarkWake ' | /usr/bin/tail -n 1 | /usr/bin/cksum | /usr/bin/awk '{print $1 ":" $2}' || true)"
  /bin/echo "pmset:$marker"
}

change_kext(){
  local action="$1" expected="$2" rc=0
  /usr/bin/kmutil "$action" -b "$KEXT_ID" >>"$LOG" 2>>"$ERRLOG" || rc=$?
  /bin/sleep 1
  read_kext
  [[ "$rc" == 0 && "$KEXT_STATE" == "$expected" ]]
}

unload_kext(){
  read_kext
  case "$KEXT_STATE" in
    off) return 0 ;;
    on) change_kext unload off ;;
    unknown) return 1 ;;
  esac
}

# 卸载并重载 KEXT：这是禁用睿频的实际动作
# 重试总耗时应控制在 20s 内（CLI/App 回执超时 45s），避免把失败误报成「守护进程未响应」
reload_kext(){
  local reason="$1" attempt=1
  log "re-disable: $reason"
  if ! unload_kext; then
    err "cannot confirm unload, state=$KEXT_STATE"
    write_state
    return 1
  fi
  while (( attempt <= MAX_LOAD_ATTEMPTS )); do
    if change_kext load on; then
      log "KEXT loaded (attempt $attempt)"
      write_state
      return 0
    fi
    err "load attempt $attempt failed, state=$KEXT_STATE"
    [[ "$KEXT_STATE" == off ]] || break
    attempt=$((attempt + 1))
    (( attempt <= MAX_LOAD_ATTEMPTS )) && /bin/sleep 1
  done
  write_state
  return 1
}

# 回执写到 root-only 目录；文件名只允许校验过的纯数字 id
respond(){
  local id="$1" ok="$2" msg="$3" tmp out
  case "$id" in
    ''|*[!0-9]*) return 0 ;;
  esac
  tmp="$ROOT_IPC/result.tmp.$id"
  out="$ROOT_IPC/result-$id"
  /usr/bin/printf 'id=%s\nok=%s\nmessage=%s\n' "$id" "$ok" "$msg" > "$tmp" || return 0
  /bin/chmod 0644 "$tmp" 2>/dev/null || true
  /bin/mv -f "$tmp" "$out"
}

purge_old_results(){
  local rf
  for rf in "$ROOT_IPC"/result-*(N) "$ROOT_IPC"/result.tmp.*(N); do
    [[ -n "$(/usr/bin/find "$rf" -mmin +10 2>/dev/null || true)" ]] && /bin/rm -f "$rf" 2>/dev/null || true
  done
}

LAST_CMD_ID=""

process_cmd_file(){
  local f="$1" base raw owner id cmd arg ok msg val
  # 拒绝符号链接与非普通文件（防止 root 跟随链接读系统文件、或把内容经由回执外泄）
  if [[ ! -f "$f" || -L "$f" ]]; then
    /bin/rm -f "$f" 2>/dev/null || true
    return 0
  fi
  owner="$(/usr/bin/stat -f '%u' "$f" 2>/dev/null || true)"
  if [[ "$owner" != "$USER_UID" ]]; then
    /bin/rm -f "$f" 2>/dev/null || true
    return 0
  fi
  raw="$(/bin/cat "$f" 2>/dev/null || true)"
  /bin/rm -f "$f" 2>/dev/null || true
  [[ -z "$raw" ]] && return 0
  (( ${#raw} <= 512 )) || return 0

  id="$(/bin/echo "$raw" | /usr/bin/grep '^id=' | /usr/bin/cut -d= -f2)"
  cmd="$(/bin/echo "$raw" | /usr/bin/grep '^cmd=' | /usr/bin/cut -d= -f2-)"
  # id 必须为纯数字，且与文件名 cmd-<id> 一致（防路径穿越 / 文件名伪造）
  case "$id" in
    ''|*[!0-9]*) return 0 ;;
  esac
  base="${f##*/}"
  [[ "$base" == "cmd-$id" ]] || return 0
  [[ "$id" == "$LAST_CMD_ID" ]] && return 0
  LAST_CMD_ID="$id"

  arg="${cmd#* }"
  cmd="${cmd%% *}"
  (( ${#cmd} <= 32 )) || return 0
  log "command #$id: $cmd $arg"
  read_config
  ok=true
  msg=""
  case "$cmd" in
    status)
      refresh_state
      [[ "$KEXT_STATE" == unknown ]] && ok=false
      msg="kext=$KEXT_STATE auto=$AUTO_DISABLE"
      ;;
    disable|reload)
      if reload_kext "cmd:$cmd"; then msg="睿频已禁用"; else ok=false; msg="禁用失败"; fi
      ;;
    enable)
      if unload_kext; then msg="睿频已恢复"; else ok=false; msg="恢复失败"; fi
      write_state
      ;;
    set-auto|set-autoboot|set-autowake)
      # set-autoboot/set-autowake 为旧命令别名，兼容旧客户端；统一控制同一个开关
      case "$arg" in
        on)  val=1 ;;
        off) val=0 ;;
        *)   val="" ;;
      esac
      if [[ -z "$val" ]]; then
        ok=false
        msg="参数错误: $arg（应为 on|off）"
      elif write_config "$val"; then
        # 触发 state 写事件，让菜单栏 App 刷新并重新读取 config 同步开关显示
        refresh_state
        msg="自动禁用=$([[ "$AUTO_DISABLE" == 1 ]] && echo 开 || echo 关)"
      else
        ok=false
        msg="自动禁用配置保存失败"
        err "failed to save $CONFIG"
      fi
      ;;
    *) ok=false; msg="未知命令: $cmd" ;;
  esac
  respond "$id" "$ok" "$msg"
}

handle_commands(){
  local f
  for f in "$USER_IPC"/cmd-*(N); do
    [[ -e "$f" || -L "$f" ]] || continue
    process_cmd_file "$f"
  done
}

ensure_dirs
cleanup_log_temps
maintain_logs
migrate_legacy_config
read_config
log "daemon started"
# 启动即写一次 state，避免刚安装/刚开机、120s 重载还没发生时 state 为空，
# 导致菜单栏 App 与 CLI status 显示"未知"。
refresh_state

BOOT_TICKS=$((BOOT_DELAY / CMD_INTERVAL))
log "boot auto-disable check scheduled in ${BOOT_DELAY}s"

LAST_WAKE="$(wake_marker)"
log "watcher active, marker=$LAST_WAKE"

WAKE_TICKS=$((POLL_INTERVAL / CMD_INTERVAL))
TICK=0
PENDING_WAKE=0
WAKE_FIRE=0

handle_commands
while true; do
  /bin/sleep "$CMD_INTERVAL"
  TICK=$((TICK + 1))
  (( TICK % 60 == 0 )) && purge_old_results
  # 每 30 分钟兜底检查日志上限（覆盖 launchd stdio 等绕过 log()/err() 的写入）
  (( TICK % 360 == 0 )) && maintain_logs

  # 先处理本轮等待期间到达的开关命令，再决定是否执行到期的重载。
  handle_commands
  if (( TICK == BOOT_TICKS )); then
    read_config
    if [[ "$AUTO_DISABLE" == "1" ]]; then
      reload_kext "boot" || true
      LAST_WAKE="$(wake_marker)"
    else
      log "auto-disable off, skip boot reload"
    fi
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
