#!/bin/zsh
# 本地/CI 一键测试：语法 → 路径 → 内嵌资源 → 单测 → mock daemon 集成与安全回归测试
set -euo pipefail

ROOT="${0:A:h:h}"
cd "$ROOT"

pass(){ printf '  \033[32m✓\033[0m %s\n' "$*"; }
fail(){ printf '  \033[31m✗\033[0m %s\n' "$*" >&2; exit 1; }
section(){ printf '\n==> %s\n' "$*"; }

section "1/5 shell 脚本语法检查"
for f in scripts/*.sh tests/*.sh Daemon/*.sh; do
  /bin/zsh -n "$f" || fail "语法错误: $f"
done
pass "scripts、tests 和 Daemon 的 shell 脚本语法正确"

section "2/5 绝对路径存在性检查"
./scripts/check-paths.sh || fail "存在无效的绝对路径"
pass "Swift 和 shell 源文件引用的系统工具路径有效"

/bin/zsh tests/release.sh || fail "发布流程回归测试失败"
pass "离线演练、发布拦截、首次发布与同提交重试通过"

section "3/5 内嵌资源与源文件一致性"
if [[ ! -f CLI/Embedded.swift ]]; then
  ./scripts/build.sh >/dev/null 2>&1
fi
/usr/bin/python3 - <<'PY' || exit 1
import base64, re, pathlib, sys
root = pathlib.Path('.')
src = (root / 'CLI/Embedded.swift').read_text()
def dec(name):
    m = re.search(name + r' = String\(data: Data\(base64Encoded: "([^"]+)"', src)
    return base64.b64decode(m.group(1)).decode() if m else None
checks = [
    ('daemon 脚本', dec('daemonScript'), (root/'Daemon/turboguard-daemon.sh').read_text()),
    ('plist',       dec('plist'),        (root/'Daemon/com.local.turboguard.plist').read_text()),
    ('版本号',      re.search(r'version = "([^"]+)"', src).group(1), (root/'VERSION').read_text().strip()),
]
for name, embedded, source in checks:
    if embedded != source:
        print(f'  不一致: {name}', file=sys.stderr)
        sys.exit(1)
PY
pass "daemon 模板、plist、版本号与源文件一致"

# 与发版使用相同的编译入口，在 Apple Silicon runner 上也校验 Intel 产物。
old_resource="build/release/TurboGuard.app/Contents/Resources/retired-test-resource"
/bin/mkdir -p "${old_resource:h}"
/usr/bin/touch "$old_resource"
./scripts/build.sh --release
[[ ! -e "$old_resource" ]] || fail "发布包混入上次构建的资源"
/usr/bin/codesign --verify --deep --strict build/release/TurboGuard.app
/usr/bin/codesign --verify --strict build/release/turboguard
pass "Intel 发布包的架构、最低系统版本和签名正确"

section "4/5 CLI 核心逻辑单元测试"
TMP="$(mktemp -d)"
trap '/bin/rm -rf "$TMP"' EXIT
swiftc CLI/Core.swift tests/main.swift -o "$TMP/core-tests" || fail "单测编译失败"
"$TMP/core-tests" || fail "单测未通过"
pass "单测全部通过"

/bin/zsh tests/install.sh || fail "安装与升级回归测试失败"
pass "首次安装、本地 App 版本校验、升级中断回滚与重试通过"
/bin/zsh tests/menu.sh || fail "菜单状态与升级脚本回归失败"
pass "菜单文件监听、命令目录重建和升级后启动结果正确"

section "5/5 mock daemon 命令通道、旧配置迁移与安全回归测试"
mkdir -p "$TMP/bin" "$TMP/home/Library/Application Support/TurboGuard/ipc" "$TMP/root"
cat > "$TMP/bin/kmutil" <<MOCK
#!/bin/zsh
S="$TMP/tg-test-kext.state"
echo "\$1" >> "$TMP/kmutil.calls"
[[ -f "$TMP/fail-\$1" ]] && exit 71
case "\$1" in
  showloaded)
    if [[ "\$(cat "\$S")" == loaded ]]; then
      echo "  223 0 x com.rugarciap.DisableTurboBoost (0.0.1)"
    fi ;;
  load) echo loaded > "\$S" ;;
  unload) echo unloaded > "\$S" ;;
esac
MOCK
chmod +x "$TMP/bin/kmutil"
echo loaded > "$TMP/tg-test-kext.state"

USER_SUPPORT="$TMP/home/Library/Application Support/TurboGuard"
USER_IPC="$USER_SUPPORT/ipc"
ROOT_SUPPORT="$TMP/root/Library/Application Support/TurboGuard"
ROOT_IPC="$ROOT_SUPPORT/ipc"

# 旧版遗留：config 在用户目录，旧格式混合态 AUTO_BOOT=1 / AUTO_WAKE=0（按统一语义应为「关」）
printf 'AUTO_BOOT=1\nAUTO_WAKE=0\n' > "$USER_SUPPORT/config"

# 生成测试 daemon：替换用户/root 路径、注入 mock kmutil、关闭开机重载、缩短命令轮询、日志落到临时目录
sed -e "s|__USER_HOME__|$TMP/home|g" \
    -e "s|__USER_UID__|$(id -u)|g" \
    -e "s|ROOT_SUPPORT=\"/Library/Application Support/TurboGuard\"|ROOT_SUPPORT=\"$ROOT_SUPPORT\"|" \
    -e "s|BOOT_DELAY=120|BOOT_DELAY=99999|" \
    -e "s|CMD_INTERVAL=5|CMD_INTERVAL=1|" \
    -e 's|/bin/sleep 1$|/bin/sleep 0.05|' \
    -e "s|/usr/bin/kmutil|$TMP/bin/kmutil|g" \
    -e "s|LOG=\"/var/log/turboguard.log\"|LOG=\"$TMP/run.log\"|" \
    -e "s|ERRLOG=\"/var/log/turboguard-error.log\"|ERRLOG=\"$TMP/err.log\"|" \
    -e "s|LOG_MAX_LINES=500|LOG_MAX_LINES=8|" \
    -e "s|LOG_TRIM_THRESHOLD=600|LOG_TRIM_THRESHOLD=10|" \
    -e "s|LOG_MAX_BYTES=262144|LOG_MAX_BYTES=4096|" \
    -e "s|ERRLOG_MAX_LINES=200|ERRLOG_MAX_LINES=4|" \
    -e "s|ERRLOG_TRIM_THRESHOLD=240|ERRLOG_TRIM_THRESHOLD=6|" \
    -e "s|ERRLOG_MAX_BYTES=131072|ERRLOG_MAX_BYTES=1024|" \
    Daemon/turboguard-daemon.sh > "$TMP/daemon.sh"
chmod +x "$TMP/daemon.sh"
# 预置启动时残留的裁剪临时文件，验证 daemon 启动会清理
: > "$TMP/run.log.trim.999"
"$TMP/daemon.sh" &
DAEMON_PID=$!
trap 'kill $DAEMON_PID 2>/dev/null || true; /bin/rm -rf "$TMP"' EXIT
sleep 1
# 等待 daemon 完成启动初始化（迁移 config + 写首个 state），最多 5 秒
for _ in {1..50}; do
  [[ -f "$ROOT_IPC/state" ]] && break
  sleep 0.1
done
[[ ! -e "$TMP/run.log.trim.999" ]] || fail "启动未清理残留的日志裁剪临时文件"

COUNTER=1000
SEND_OUT=""
send(){   # send <cmd>：写 cmd-<id>，等 result-<id>，回执内容存入 SEND_OUT
  local id cmd="$1" f i=0
  (( COUNTER++ )); id=$COUNTER
  f="$USER_IPC/cmd-$id"
  printf 'id=%s\ncmd=%s\n' "$id" "$cmd" > "$f"
  while (( i < 80 )); do
    if [[ -f "$ROOT_IPC/result-$id" ]]; then
      SEND_OUT="$(cat "$ROOT_IPC/result-$id")"
      return 0
    fi
    sleep 0.1; i=$((i+1))
  done
  return 1
}
send_expect(){  # send_expect <cmd> <grep 模式>
  local cmd="$1" pat="$2"
  send "$cmd" || fail "命令超时: $cmd"
  print -r -- "$SEND_OUT" | grep -q -- "$pat" || { echo "$SEND_OUT"; fail "回执不符: $cmd 期望含 $pat"; }
}

# 1) 旧 config 迁移、旧格式 AND 语义、初始 state 写到 root 目录（不写用户目录）
[[ "$(cat "$ROOT_SUPPORT/config")" == "AUTO_DISABLE=0" ]] || fail "旧 config 未迁移或旧格式语义错误"
[[ "$(cat "$ROOT_IPC/state")" == "kext=on" ]] || fail "daemon 启动未写 root state"
if [[ -e "$USER_IPC/state" || -e "$USER_IPC/result" ]]; then fail "daemon 不应向用户目录写状态/回执文件"; fi

# 2) 基本命令往返
send_expect "status" "kext=on auto=0"
send_expect "enable" "睿频已恢复"
[[ "$(cat "$TMP/tg-test-kext.state")" == "unloaded" ]] || fail "enable 未卸载 KEXT"
[[ "$(cat "$ROOT_IPC/state")" == "kext=off" ]] || fail "enable 未写 state=off"
send_expect "disable" "睿频已禁用"
[[ "$(cat "$TMP/tg-test-kext.state")" == "loaded" ]] || fail "disable 未加载 KEXT"
[[ "$(cat "$ROOT_IPC/state")" == "kext=on" ]] || fail "disable 未写 state=on"

# 3) 自动禁用开关、持久化与非法参数
send_expect "set-auto on" "自动禁用=开"
[[ "$(cat "$ROOT_SUPPORT/config")" == "AUTO_DISABLE=1" ]] || fail "set-auto on 未持久化"
send_expect "set-auto off" "自动禁用=关"
[[ "$(cat "$ROOT_SUPPORT/config")" == "AUTO_DISABLE=0" ]] || fail "set-auto off 未持久化"
send_expect "set-auto bogus" "ok=false"

# 4) 安全回归：非法 id（路径穿越）被拒绝，不产生回执、不落任何文件
printf 'id=7/../../escape\ncmd=status\n' > "$USER_IPC/cmd-7"
sleep 2
if [[ -e "$ROOT_IPC/result-7" ]]; then fail "非法 id 不应产生回执"; fi
if [[ -e "$TMP/escape" || -e "$ROOT_SUPPORT/escape" || -e "$TMP/root/Library/escape" ]]; then fail "路径穿越文件被创建"; fi
if [[ -e "$USER_IPC/cmd-7" ]]; then fail "非法命令文件未被清理"; fi

# 5) 安全回归：符号链接命令被拒绝，目标文件不受影响
printf 'id=8\ncmd=status\n' > "$TMP/secret"
ln -s "$TMP/secret" "$USER_IPC/cmd-8"
sleep 2
if [[ -L "$USER_IPC/cmd-8" ]]; then fail "符号链接命令未被清理"; fi
if [[ -e "$ROOT_IPC/result-8" ]]; then fail "符号链接命令不应被执行"; fi
if [[ "$(cat "$TMP/secret")" != $'id=8\ncmd=status' ]]; then fail "符号链接目标被改动"; fi

printf 'AUTO_DISABLE=0' > "$ROOT_SUPPORT/config"
send_expect "status" "auto=0"
printf 'AUTO_DISABLE=1\r\n' > "$ROOT_SUPPORT/config"
send_expect "status" "auto=1"
printf 'AUTO_WAKE=0' > "$ROOT_SUPPORT/config"
send_expect "status" "auto=0"

# 6) root 目录下的旧格式配置（daemon 每条命令前重新读取）按 AND 语义
printf 'AUTO_BOOT=1\nAUTO_WAKE=0\n' > "$ROOT_SUPPORT/config"
send_expect "status" "auto=0"
printf 'AUTO_BOOT=1\nAUTO_WAKE=1\n' > "$ROOT_SUPPORT/config"
send_expect "status" "auto=1"

if [[ -s "$TMP/err.log" ]]; then echo "错误日志非空:"; cat "$TMP/err.log"; fail "daemon 产生错误日志"; fi
pass "命令通道、旧配置迁移、非法 id 与符号链接防护、旧格式语义全部正确"

# 6b) 日志自维护上限：写入前触发裁剪，行数回落、inode 保持不变、无临时文件残留
for i in {1..40}; do echo "seed $i"; done >> "$TMP/run.log"
LOG_INODE_BEFORE="$(/usr/bin/stat -f '%i' "$TMP/run.log")"
send_expect "status" "kext=on auto=1"
LOG_LINES_AFTER="$(/usr/bin/wc -l < "$TMP/run.log" | tr -d ' ')"
(( LOG_LINES_AFTER <= 10 )) || fail "主日志未按行数上限裁剪: $LOG_LINES_AFTER"
[[ "$(/usr/bin/stat -f '%i' "$TMP/run.log")" == "$LOG_INODE_BEFORE" ]] || fail "主日志裁剪改变了 inode"
leftovers=( "$TMP"/run.log.trim*(N) )
[[ ${#leftovers[@]} -eq 0 ]] || fail "主日志裁剪残留临时文件"
# 2048 字节的后缀从中文字符中间开始，裁剪后仍应能完整解码。
/usr/bin/python3 -c "print('测' * 2000)" >> "$TMP/run.log"
send_expect "status" "kext=on auto=1"
/usr/bin/python3 - "$TMP/run.log" <<'PY'
from pathlib import Path
import sys
lines = Path(sys.argv[1]).read_text(encoding="utf-8").splitlines()
assert lines[0].endswith("测") and "status" in lines[-1]
PY
LOG_BYTES_AFTER="$(/usr/bin/stat -f '%z' "$TMP/run.log")"
(( LOG_BYTES_AFTER <= 4096 )) || fail "主日志未按字节上限裁剪: $LOG_BYTES_AFTER"
[[ "$(/usr/bin/stat -f '%i' "$TMP/run.log")" == "$LOG_INODE_BEFORE" ]] || fail "字节裁剪改变了 inode"
pass "日志超过阈值时原地裁剪，inode 不变且无临时文件残留"

# 7) 查询失败与已卸载必须可区分，卸载未确认时不能宣称重载成功。
: > "$TMP/kmutil.calls"
/usr/bin/touch "$TMP/fail-showloaded"
send_expect "enable" "ok=false"
[[ "$(cat "$ROOT_IPC/state")" == "kext=unknown" ]] || fail "查询失败应写 unknown"
[[ "$(cat "$TMP/kmutil.calls")" == "showloaded" ]] || fail "查询失败后不应操作 KEXT"
/bin/rm "$TMP/fail-showloaded"
/usr/bin/touch "$TMP/fail-unload"
send_expect "disable" "ok=false"
[[ "$(cat "$ROOT_IPC/state")" == "kext=on" ]] || fail "卸载失败时应保留实测状态"
if /usr/bin/grep -qx load "$TMP/kmutil.calls"; then fail "卸载失败后不应继续加载"; fi
/bin/rm "$TMP/fail-unload"

# 8) 卸载成功、加载连续失败时仍应发布最终状态。外部变更可通过 status 刷新。
/usr/bin/touch "$TMP/fail-load"
send_expect "disable" "ok=false"
[[ "$(/usr/bin/grep -cx load "$TMP/kmutil.calls")" == 6 ]] || fail "加载重试次数错误"
[[ "$(cat "$ROOT_IPC/state")" == "kext=off" ]] || fail "重试耗尽后状态陈旧"
/bin/rm "$TMP/fail-load"
echo loaded > "$TMP/tg-test-kext.state"
send_expect "status" "kext=on"
[[ "$(cat "$ROOT_IPC/state")" == "kext=on" ]] || fail "主动查询未同步外部变化"

# 8b) 错误日志同样按上限原地裁剪
for i in {1..20}; do echo "seed-err $i"; done >> "$TMP/err.log"
ERR_INODE_BEFORE="$(/usr/bin/stat -f '%i' "$TMP/err.log")"
/usr/bin/touch "$TMP/fail-showloaded"
send_expect "status" "ok=false"
/bin/rm -f "$TMP/fail-showloaded"
ERR_LINES_AFTER="$(/usr/bin/wc -l < "$TMP/err.log" | tr -d ' ')"
(( ERR_LINES_AFTER <= 7 )) || fail "错误日志未按行数上限裁剪: $ERR_LINES_AFTER"
[[ "$(/usr/bin/stat -f '%i' "$TMP/err.log")" == "$ERR_INODE_BEFORE" ]] || fail "错误日志裁剪改变了 inode"
leftovers=( "$TMP"/err.log.trim*(N) )
[[ ${#leftovers[@]} -eq 0 ]] || fail "错误日志裁剪残留临时文件"
kill $DAEMON_PID
wait $DAEMON_PID 2>/dev/null || true
pass "查询、卸载、加载失败和主动刷新时的状态正确"

# 保留一个有效但写入失败的配置，命令回执与重新读取的结果必须一致。
/usr/bin/sed 's|/bin/mv -f "$tmp" "$CONFIG"|/usr/bin/false|' "$TMP/daemon.sh" > "$TMP/save-failure.sh"
echo "AUTO_DISABLE=1" > "$ROOT_SUPPORT/config"
/bin/zsh "$TMP/save-failure.sh" &
DAEMON_PID=$!
send_expect "set-auto off" "ok=false"
[[ "$SEND_OUT" == *"配置保存失败"* ]] || fail "配置写入失败时缺少错误提示"
send_expect "status" "auto=1"
[[ "$(<"$ROOT_SUPPORT/config")" == "AUTO_DISABLE=1" ]] || fail "写入失败破坏了旧配置"
leftovers=( "$ROOT_SUPPORT"/config.*(N) )
(( ${#leftovers[@]} == 0 )) || fail "配置写入失败留下临时文件"
kill $DAEMON_PID
wait $DAEMON_PID 2>/dev/null || true
pass "保存失败时保留原配置并返回错误"

# 9) 先投递开关命令，开机检查完成后再查询状态。
/usr/bin/sed 's/^BOOT_DELAY=99999$/BOOT_DELAY=1/' "$TMP/daemon.sh" > "$TMP/boot.sh"
check_boot(){
  local initial="$1" setting="$2" expected="$3"
  printf 'AUTO_DISABLE=%s\n' "$initial" > "$ROOT_SUPPORT/config"
  echo unloaded > "$TMP/tg-test-kext.state"
  : > "$TMP/run.log"
  /bin/rm -f "$ROOT_IPC/result-900"
  printf 'id=900\ncmd=set-auto %s\n' "$setting" > "$USER_IPC/cmd-900"
  /bin/zsh "$TMP/boot.sh" &
  DAEMON_PID=$!
  for _ in {1..50}; do
    /usr/bin/grep -qE 'skip boot reload|KEXT loaded' "$TMP/run.log" && break
    /bin/sleep 0.1
  done
  [[ -f "$ROOT_IPC/result-900" ]] || fail "开机等待期开关命令超时"
  /usr/bin/grep -qE 'skip boot reload|KEXT loaded' "$TMP/run.log" || fail "等待开机检查超时"
  send_expect "status" "$expected"
  kill $DAEMON_PID
  wait $DAEMON_PID 2>/dev/null || true
}
check_boot 1 off "kext=off auto=0"
check_boot 0 on "kext=on auto=1"
pass "开机时按等待结束时的开关决定是否重载"

# 只执行到期的这一轮，在 sleep 的位置投递命令，避免依赖机器速度。
/usr/bin/sed -e 's/^while true; do$/for tick in 1; do/' \
  -e 's/^BOOT_FIRE=.*/BOOT_FIRE=1/' -e 's/now=\$SECONDS/now=1/g' \
  -e 's|^  (( delay > 0 )).*|  /bin/mv "$request" "$USER_IPC/cmd-901"|' \
  "$TMP/boot.sh" > "$TMP/deadline.sh"
/usr/bin/grep -q '^for tick in 1; do$' "$TMP/deadline.sh" || fail "未能限制测试循环"
/usr/bin/sed -e 's/^BOOT_FIRE=1$/BOOT_FIRE=99999/' \
  -e 's/^WAKE_FIRE=0$/WAKE_FIRE=1/' \
  "$TMP/deadline.sh" > "$TMP/wake.sh"
for timer in boot wake; do
  script="$TMP/deadline.sh"
  [[ "$timer" == wake ]] && script="$TMP/wake.sh"
  for setting in off on; do
    initial=0
    [[ "$setting" == off ]] && initial=1
    echo "AUTO_DISABLE=$initial" > "$ROOT_SUPPORT/config"
    echo unloaded > "$TMP/tg-test-kext.state"
    /bin/rm -f "$ROOT_IPC/result-901"
    printf 'id=901\ncmd=set-auto %s\n' "$setting" > "$TMP/request"
    request="$TMP/request" /bin/zsh "$script"
    /usr/bin/grep -qx 'ok=true' "$ROOT_IPC/result-901" || fail "$timer 未处理末轮命令"
    [[ "$(<"$ROOT_IPC/state")" == "kext=$setting" ]] || fail "$timer 到期前切换 $setting 未生效"
  done
done
pass "开机和唤醒最后一轮的开关命令在自动重载前生效"
/bin/zsh tests/daemon.sh "$TMP" || fail "daemon 异常恢复或定时测试失败"
pass "过期命令、迁移与同步失败、唤醒重叠和日志回写恢复正确"

printf '\n所有测试通过 ✓\n'
