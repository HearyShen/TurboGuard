#!/bin/zsh
# 使用 scripts/test.sh 已隔离的 daemon 和模拟 kmutil，按步骤推进时间。
set -eu
trial="$1"
[[ -x "$trial/bin/kmutil" && -s "$trial/daemon.sh" ]]
/usr/bin/grep -qF "$trial/bin/kmutil" "$trial/daemon.sh"
if /usr/bin/grep -Eq '/usr/bin/kmutil|/var/log/|^ROOT_SUPPORT="/Library/' "$trial/daemon.sh"; then exit 1; fi

/usr/bin/sed -e '/^ensure_dirs$/,/^refresh_state$/d' \
  -e '/^BOOT_FIRE=/,/^log "watcher active/d' -e '/^TICK=0/,$d' \
  -e 's/now=\$SECONDS/now=$test_now/g' -e 's/EPOCHSECONDS/test_epoch/g' \
  -e 's|/usr/sbin/sysctl|/usr/bin/false|' -e 's|/usr/bin/pmset -g log|/bin/cat "$trial/pmset.log"|' \
  -e 's|/bin/mv -f "$tmp" "$CONFIG"|/usr/bin/false|' \
  "$trial/daemon.sh" > "$trial/functions.sh"
source "$trial/functions.sh"
test_epoch=$EPOCHSECONDS

# 迁移失败时继续应用旧值，含末行无换行。
/bin/rm -f "$CONFIG"
printf 'AUTO_DISABLE=0' > "$LEGACY_CONFIG"
migrate_legacy_config
read_config
[[ "$AUTO_DISABLE" == 0 && ! -f "$CONFIG" ]]

# 用文件时间模拟客户端退出后遗留的命令。过期命令没有产生扩展操作。
: > "$trial/kmutil.calls"
printf 'id=920\ncmd=disable\n' > "$USER_IPC/cmd-920.sb-partial"
handle_commands
[[ -f "$USER_IPC/cmd-920.sb-partial" && ! -f "$ROOT_IPC/result-920" ]]
/bin/mv "$USER_IPC/cmd-920.sb-partial" "$USER_IPC/cmd-920"
/usr/bin/touch -t 200001010000 "$USER_IPC/cmd-920"
handle_commands
/usr/bin/grep -q '已过期' "$ROOT_IPC/result-920"
[[ ! -s "$trial/kmutil.calls" ]]
/usr/bin/touch "$ROOT_IPC/result-919"
/usr/bin/touch -t 200001010000 "$ROOT_IPC/result-920"
purge_old_results
[[ ! -f "$ROOT_IPC/result-920" && -f "$ROOT_IPC/result-919" ]]

# 临近超时的操作保持初始状态。若在卸载期间到期，仍执行首次恢复加载。
(
  echo loaded > "$trial/tg-test-kext.state"
  if reload_kext cmd:disable $((test_epoch + 1)); then exit 1; fi
  [[ "$(<"$trial/kmutil.calls")" == showloaded && "$(<"$STATE_FILE")" == kext=on ]]
  functions -c change_kext normal_change
  change_kext(){
    normal_change "$@" || return 1
    if [[ "$1" == unload ]]; then test_epoch=$((test_epoch + 5)); fi
  }
  : > "$trial/kmutil.calls"
  reload_kext cmd:disable $((test_epoch + 3))
  [[ "$(<"$STATE_FILE")" == kext=on ]]
  [[ "$(/usr/bin/grep -cx unload "$trial/kmutil.calls")" == 1 ]]
  [[ "$(/usr/bin/grep -cx load "$trial/kmutil.calls")" == 1 ]]
  # 过期后首次恢复加载若失败，报告真实状态并停止后续重试。
  : > "$trial/kmutil.calls"
  /usr/bin/touch "$trial/fail-load"
  if reload_kext cmd:disable $((test_epoch + 3)); then exit 1; fi
  /bin/rm "$trial/fail-load"
  [[ "$(/usr/bin/grep -cx load "$trial/kmutil.calls")" == 1 && "$(<"$STATE_FILE")" == kext=off ]]
)

# 已卸载，但复查失败或卸载命令报错。只有确认 off 才能恢复加载。
(
  functions -c change_kext normal_change
  change_kext(){
    if [[ "$1" == unload ]]; then
      if [[ "$fault" != nonzero ]]; then : > "$trial/fail-showloaded"; fi
      normal_change "$@" || true
      if [[ "$fault" == once ]]; then /bin/rm "$trial/fail-showloaded"; fi
      return 1
    fi
    normal_change "$@"
  }
  for fault in once nonzero persistent; do
    echo loaded > "$trial/tg-test-kext.state"
    : > "$trial/kmutil.calls"
    if [[ "$fault" == persistent ]]; then
      if reload_kext cmd:disable; then exit 1; fi
      [[ "$(<"$STATE_FILE")" == kext=unknown ]]
      [[ "$(<"$trial/kmutil.calls")" == $'showloaded\nunload\nshowloaded\nshowloaded' ]]
      /bin/rm "$trial/fail-showloaded"
    else
      reload_kext cmd:disable
      [[ "$(<"$STATE_FILE")" == kext=on && "$(/usr/bin/grep -cx load "$trial/kmutil.calls")" == 1 ]]
    fi
  done
)

# 状态文件暂时不可写。修复后重新同步，并核实关闭自动禁用时只刷新状态。
STATE_FILE="$ROOT_IPC"
printf 'id=921\ncmd=disable\n' > "$USER_IPC/cmd-921"
handle_commands 2>/dev/null
/usr/bin/grep -qx 'ok=false' "$ROOT_IPC/result-921"
/usr/bin/grep -q '菜单状态同步失败' "$ROOT_IPC/result-921"
[[ "$STATE_DIRTY" == 1 ]]
STATE_FILE="$ROOT_IPC/state"
refresh_state
[[ "$STATE_DIRTY" == 0 && "$(<"$STATE_FILE")" == kext=on ]]
echo unloaded > "$trial/tg-test-kext.state"
: > "$trial/kmutil.calls"
auto_disable wake
[[ "$(<"$STATE_FILE")" == kext=off && "$(<"$trial/kmutil.calls")" == showloaded ]]

# 首次切到 pmset：旧记录和唤醒计划不触发，新事件只触发一次，主来源恢复不重复排队。
: > "$trial/pmset.log"
[[ -z "$(wake_marker)" ]]
(
  WAKE_FIRE=0
  test_epoch=1704067200
  record_wake sysctl:1704067100 100
  test_epoch=1704067210
  echo '2024-01-01 07:59:59 +0800 Wake             old' > "$trial/pmset.log"
  echo '2024-01-01 08:00:01 +0800 Wake Requests    planned' >> "$trial/pmset.log"
  (
    record_wake "$(wake_marker)" 110
    [[ "$WAKE_FIRE" == 0 ]]
    record_wake sysctl:1704067205 120
    [[ "$WAKE_FIRE" == 140 ]]
  )
  echo '2024-01-01 08:00:05 +0800 DarkWake         new' >> "$trial/pmset.log"
  [[ "$(wake_marker)" == pmset:1704067205 ]]
  record_wake "$(wake_marker)" 110
  [[ "$WAKE_FIRE" == 130 ]]
  record_wake "$(wake_marker)" 120
  record_wake sysctl:1704067205 125
  [[ "$WAKE_FIRE" == 130 ]]
)

# 两个任务同轮到期时只执行一次重载。
wake_marker(){ echo "$test_marker"; }
echo AUTO_DISABLE=1 > "$CONFIG"
BOOT_FIRE=120
WAKE_FIRE=0
NEXT_POLL=100
LAST_SYSCTL=sysctl:1
test_now=100
test_marker=sysctl:2
check_timers
[[ "$WAKE_FIRE" == 120 ]]
test_now=120
check_timers
[[ "$BOOT_FIRE" == 0 && "$WAKE_FIRE" == 0 ]]
[[ "$(/usr/bin/grep -cx load "$trial/kmutil.calls")" == 1 ]]

# 到期时检测到另一次唤醒，改从最后一次变化计时。
: > "$trial/kmutil.calls"
test_now=130
test_marker=sysctl:3
check_timers
test_now=150
test_marker=sysctl:4
check_timers
[[ "$WAKE_FIRE" == 170 && ! -s "$trial/kmutil.calls" ]]
test_now=171
check_timers
[[ "$(/usr/bin/grep -cx load "$trial/kmutil.calls")" == 1 ]]

# 备用来源持续工作时只接受更新的事件；回到主来源后仍能识别下一次变化。
record_wake pmset:$((test_epoch - 1)) 180
record_wake sysctl:4 190
[[ "$WAKE_FIRE" == 0 ]]
test_epoch=$((test_epoch + 20))
record_wake pmset:$((test_epoch - 10)) 210
[[ "$WAKE_FIRE" == 230 ]]
record_wake pmset:$((test_epoch - 15)) 215
[[ "$WAKE_FIRE" == 230 ]]
record_wake pmset:$test_epoch 220
record_wake sysctl:6 225
[[ "$WAKE_FIRE" == 240 ]]
record_wake sysctl:7 230
[[ "$WAKE_FIRE" == 250 ]]

# 部分回写的文件包含新内容，保存原副本并继续限制活动日志。
mixed="$trial/mixed.log"
echo previous > "$mixed.recover"
echo partial > "$mixed"
inode="$(/usr/bin/stat -f %i "$mixed")"
recover_log "$mixed" 2>"$trial/conflict"
[[ "$(<"$mixed")" == partial && "$(<"$mixed.recover.previous")" == previous ]]
for i in {1..15}; do echo "new $i"; done >> "$mixed"
trim_log "$mixed" 5 10 4096
[[ "$(/usr/bin/wc -l < "$mixed" | /usr/bin/tr -d ' ')" == 5 ]]
[[ "$(/usr/bin/tail -n 1 "$mixed")" == 'new 15' && "$(<"$mixed.recover.previous")" == previous ]]
[[ "$(/usr/bin/stat -f %i "$mixed")" == "$inode" && ! -e "$mixed.recover" ]]

# 只在此用例注入回写失败，避免影响前面测试正常写入的日志。
/usr/bin/sed -n '/^trim_log(){/,/^}/p' "$trial/functions.sh" |
  /usr/bin/sed 's|/bin/cat "$f.recover"|/usr/bin/false|' > "$trial/fail-trim.sh"
source "$trial/fail-trim.sh"
# 回写失败保留可读内容。重启时再尝试恢复此前保存的副本。
for i in {1..12}; do echo "line $i"; done > "$trial/trim.log"
if trim_log "$trial/trim.log" 5 10 4096 2>"$trial/diagnostic"; then exit 1; fi
/usr/bin/grep -q 'log trim failed' "$trial/diagnostic"
[[ "$(/usr/bin/tail -n 1 "$trial/trim.log")" == "line 12" ]]
/bin/mv "$trial/trim.log" "$trial/trim.log.recover"
: > "$trial/trim.log"
recover_log "$trial/trim.log"
[[ -s "$trial/trim.log" && ! -e "$trial/trim.log.recover" ]]
