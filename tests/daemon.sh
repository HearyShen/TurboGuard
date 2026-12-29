#!/bin/zsh
# 使用 scripts/test.sh 已隔离的 daemon 和模拟 kmutil，按步骤推进时间。
set -eu
trial="$1"
[[ -x "$trial/bin/kmutil" && -s "$trial/daemon.sh" ]]
/usr/bin/grep -qF "$trial/bin/kmutil" "$trial/daemon.sh"
if /usr/bin/grep -Eq '/usr/bin/kmutil|/var/log/|^ROOT_SUPPORT="/Library/' "$trial/daemon.sh"; then exit 1; fi

/usr/bin/sed -e '/^ensure_dirs$/,/^refresh_state$/d' \
  -e '/^BOOT_FIRE=/,/^log "watcher active/d' -e '/^TICK=0/,$d' \
  -e 's/now=\$SECONDS/now=$test_now/g' \
  -e 's|/usr/sbin/sysctl|/usr/bin/false|' -e 's|/usr/bin/pmset|/usr/bin/false|' \
  -e 's|/bin/mv -f "$tmp" "$CONFIG"|/usr/bin/false|' \
  "$trial/daemon.sh" > "$trial/functions.sh"
source "$trial/functions.sh"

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

# 采样失败不触发唤醒。两个任务同轮到期时只执行一次重载。
[[ -z "$(wake_marker)" ]]
wake_marker(){ echo "$test_marker"; }
echo AUTO_DISABLE=1 > "$CONFIG"
BOOT_FIRE=120
WAKE_FIRE=0
NEXT_POLL=100
LAST_WAKE=sysctl:1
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
