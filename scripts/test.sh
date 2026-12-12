#!/bin/zsh
# 本地/CI 一键测试：语法 → 路径 → 内嵌资源 → 单测 → mock daemon 集成测试
set -euo pipefail

ROOT="${0:A:h:h}"
cd "$ROOT"

pass(){ printf '  \033[32m✓\033[0m %s\n' "$*"; }
fail(){ printf '  \033[31m✗\033[0m %s\n' "$*" >&2; exit 1; }
section(){ printf '\n==> %s\n' "$*"; }

section "1/5 shell 脚本语法检查"
for f in scripts/*.sh Daemon/turboguard-daemon.sh; do
  [[ "$f" == "scripts/test.sh" ]] && continue
  zsh -n "$f" || fail "语法错误: $f"
done
pass "所有 shell 脚本语法正确"

section "2/5 绝对路径存在性检查"
./scripts/check-paths.sh || fail "存在无效的绝对路径"
pass "所有绝对路径有效"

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

section "4/5 CLI 核心逻辑单元测试"
TMP="$(mktemp -d)"
trap '/bin/rm -rf "$TMP"' EXIT
swiftc CLI/Core.swift tests/main.swift -o "$TMP/core-tests" || fail "单测编译失败"
"$TMP/core-tests" || fail "单测未通过"
pass "单测全部通过"

section "5/5 mock daemon 命令通道集成测试"
# 用 mock kmutil + 缩短延时的 daemon，验证命令信箱往返与 config 持久化
mkdir -p "$TMP/bin" "$TMP/home"
cat > "$TMP/bin/kmutil" <<MOCK
#!/bin/zsh
S="$TMP/tg-test-kext.state"
case "\$1" in
  showloaded) [[ "\$(cat "\$S" 2>/dev/null)" == loaded ]] && echo "  223 0 x com.rugarciap.DisableTurboBoost (0.0.1)" ;;
  load) echo loaded > "\$S" ;;
  unload) echo unloaded > "\$S" ;;
esac
MOCK
chmod +x "$TMP/bin/kmutil"
echo loaded > "$TMP/tg-test-kext.state"
# 生成测试 daemon：替换用户路径、注入 mock kmutil、关掉开机重载、日志改到临时目录
sed -e "s|__USER_HOME__|$TMP/home|g" \
    -e "s|__USER_UID__|$(id -u)|g" \
    -e "s|BOOT_DELAY=120|BOOT_DELAY=99999|" \
    -e "s|/usr/bin/kmutil|$TMP/bin/kmutil|g" \
    -e "s|LOG=\"/var/log/turboguard.log\"|LOG=\"$TMP/run.log\"|" \
    -e "s|ERRLOG=\"/var/log/turboguard-error.log\"|ERRLOG=\"$TMP/err.log\"|" \
    Daemon/turboguard-daemon.sh > "$TMP/daemon.sh"
chmod +x "$TMP/daemon.sh"
"$TMP/daemon.sh" &
DAEMON_PID=$!
trap 'kill $DAEMON_PID 2>/dev/null; /bin/rm -rf "$TMP"' EXIT
sleep 1
IPC="$TMP/home/Library/Application Support/TurboGuard/ipc"
send(){
  local id="$1" cmd="$2" i=0 rid
  printf 'id=%s\ncmd=%s\n' "$id" "$cmd" > "$IPC/command"
  while (( i < 60 )); do
    [[ -f "$IPC/result" ]] && rid=$(grep '^id=' "$IPC/result" | cut -d= -f2)
    [[ "$rid" == "$id" ]] && return 0
    sleep 0.1; i=$((i+1))
  done
  return 1
}
send 1 "status"              || fail "status 命令超时"
send 2 "enable"              || fail "enable 命令超时"
[[ "$(cat "$TMP/tg-test-kext.state")" == "unloaded" ]] || fail "enable 未卸载 KEXT"
[[ "$(cat "$IPC/state")" == "kext=off" ]] || fail "enable 未写 state=off"
send 3 "disable"             || fail "disable 命令超时"
[[ "$(cat "$TMP/tg-test-kext.state")" == "loaded" ]] || fail "disable 未加载 KEXT"
[[ "$(cat "$IPC/state")" == "kext=on" ]] || fail "disable 未写 state=on"
send 4 "set-auto off"        || fail "set-auto 命令超时"
[[ "$(cat "$TMP/home/Library/Application Support/TurboGuard/config")" == "AUTO_DISABLE=0" ]] || fail "set-auto 未持久化 config"
kill $DAEMON_PID 2>/dev/null || true
[[ -s "$TMP/err.log" ]] && { echo "错误日志非空:"; cat "$TMP/err.log"; fail "daemon 产生错误日志"; }
pass "命令通道往返、KEXT 状态、state 与 config 持久化全部正确"

printf '\n所有测试通过 ✓\n'
