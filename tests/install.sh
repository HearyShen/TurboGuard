#!/bin/zsh
# 在临时目录运行两版 CLI。测试副本中的系统目录、下载和服务管理全部重定向。
set -euo pipefail
cd "${0:A:h:h}"
trial="$(/usr/bin/mktemp -d)"
trial="${trial:A}"
trap '/bin/rm -rf "$trial"' EXIT
/bin/mkdir -p "$trial"/{Applications,Library/LaunchDaemons,tmp,source/TurboGuard.app/Contents/MacOS}

for file in main.swift ops.swift; do
  /usr/bin/sed \
    -e "s|NSHomeDirectory()|\"$trial/user\"|g" \
    -e "s|NSTemporaryDirectory()|\"$trial/tmp/\"|g" \
    -e "s|home + \"/Library/|\"$trial/user/Library/|g" \
    -e 's|send("status", timeout: 15)|send("status", timeout: 2)|' \
    -e "s|\"/Library/|\"$trial/Library/|g" \
    -e "s|\"/Applications/|\"$trial/Applications/|g" \
    -e "s|\"/usr/local/|\"$trial/usr/local/|g" \
    -e "s|\"/var/log/|\"$trial/log/|g" \
    -e "s|\"/usr/bin/sudo\"|\"$trial/admin\"|g" \
    -e "s|\"/usr/bin/curl\"|\"$trial/fetch\"|g" \
    -e "s|\"/usr/bin/pkill\"|\"$trial/stop-app\"|g" \
    -e "s|\"/usr/bin/pgrep\"|\"$trial/check-app\"|g" \
    -e 's|"/usr/bin/open"|"/usr/bin/false"|g' \
    "CLI/$file" > "$trial/$file"
done
if /usr/bin/grep -Eq '"/(usr/bin/(sudo|curl|pkill|pgrep|open)"|Applications/|Library/|usr/local/)' "$trial"/*.swift; then
  echo "测试副本的系统路径未完全重定向" >&2
  exit 1
fi

/bin/cat > "$trial/admin" <<'ADMIN'
#!/bin/zsh
set -eu
base="${0:A:h}"
[[ "$1" == -n ]] && exit 0
shift 3
case "$1" in
  /bin/launchctl)
    case "$2" in
      print)
        if [[ -e "$base/post-fail" && -e "$base/stopped" ]]; then
          /bin/rm "$base/post-fail"
          exit 1
        fi
        if [[ -e "$base/lag" && -e "$base/stopped" ]]; then
          if (( $(<"$base/lag") > 0 )); then
            echo $(( $(<"$base/lag") - 1 )) > "$base/lag"
            exit 0
          fi
        fi
        [[ ! -e "$base/fail-query" ]] || exit 1
        [[ "$3" == system/com.local.turboguard && -f "$base/registered" ]] || exit 113 ;;
      bootout)
        if [[ -e "$base/reject-rollback" ]] && ! /usr/bin/grep -qx old "$base/usr/local/sbin/turboguard-daemon"; then
          exit 1
        fi
        [[ ! -e "$base/fail-stop" ]] || exit 1
        [[ ! -e "$base/still-loaded" ]] || exit 0
        /usr/bin/touch "$base/stopped"
        /bin/rm -f "$base/running" "$base/registered" ;;
      bootstrap)
        /usr/bin/touch "$base/registered"
        if /usr/bin/grep -qx old "$base/usr/local/sbin/turboguard-daemon"; then
          [[ ! -e "$base/old-unresponsive" ]] || exit 0
        else
          [[ ! -e "$base/fail-service" ]] || exit 1
          [[ ! -e "$base/fail-probe" ]] || exit 0
        fi
        /usr/bin/touch "$base/running" ;;
    esac ;;
  /usr/bin/install)
    [[ "$argv[-1]" == "$base"/* ]] || exit 2
    if [[ -e "$base/pause-cli" && "$argv[-1]" == "$base/usr/local/bin/turboguard" ]]; then
      /usr/bin/touch "$base/switching"
      for _ in {1..200}; do
        [[ -e "$base/pause-cli" ]] || break
        /bin/sleep 0.05
      done
      exit 1
    fi
    if [[ -e "$base/fail-cli" && "$argv[-1]" == "$base/usr/local/bin/turboguard" ]]; then exit 1; fi
    shift
    /usr/bin/install -U "$@" ;;
  /bin/mkdir|/bin/mv|/bin/rm|/bin/rmdir)
    utility="$1"
    shift
    if [[ "$utility" == /bin/rm && "$argv[-1]" == *.backup-* && -f "$base/keep-backups" ]]; then exit 1; fi
    for item in "$@"; do
      [[ "$item" == -* || "$item" == "$base"/* ]] || exit 2
    done
    if [[ "$utility" == /bin/rm && "$argv[-1]" == "$base/usr/local/bin/turboguard" && -f "$base/fail-remove" ]]; then
      exit 1
    fi
    "$utility" "$@" ;;
  /usr/sbin/chown|/bin/chmod|/usr/bin/touch) exit 0 ;;
  *) exit 2 ;;
esac
ADMIN

/bin/cat > "$trial/stop-app" <<'STOP'
#!/bin/zsh
base="${0:A:h}"
echo "$base/Applications/TurboGuard.app/Contents/MacOS/TurboGuard" | /usr/bin/grep -Eq -- "$2" || exit 2
if echo "$base/build/TurboGuard.app/Contents/MacOS/TurboGuard" | /usr/bin/grep -Eq -- "$2"; then exit 2; fi
[[ ! -e "$base/fail-app" ]] || exit 2
exit 1
STOP
printf '#!/bin/zsh\n[[ -e "$0:h/still-running" ]]\n' > "$trial/check-app"
/bin/chmod +x "$trial/stop-app" "$trial/check-app"

/bin/cat > "$trial/fetch" <<'FETCH'
#!/bin/zsh
set -eu
base="${0:A:h}"
out="$argv[-1]"
[[ "$out" == "$base"/* ]] || exit 2
case "$argv[-3]" in
  */latest/download/latest-version)
    if [[ -f "$base/http-error" ]]; then
      /bin/cat "$base/http-error"
    else
      printf 200
      /bin/cp "$base/version" "$out"
    fi ;;
  */download/v2.0.0/turboguard|*/latest/download/turboguard)
    /usr/bin/touch "$base/downloaded"
    if [[ -f "$base/wrong-version" ]]; then
      /bin/cp "$base/cli-1" "$out"
    else
      /bin/cp "$base/cli-2" "$out"
    fi ;;
  */download/v2.0.0/TurboGuard.app.tar.gz)
    [[ -e "$base/fail-fetch" ]] && exit 28
    /bin/cp "$base/app.tar.gz" "$out" ;;
  *) exit 2 ;;
esac
FETCH
/bin/chmod +x "$trial/admin" "$trial/fetch"

app="$trial/source/TurboGuard.app"
cli="$trial/usr/local/bin/turboguard"
installed="$trial/Applications/TurboGuard.app"
support="$trial/Library/Application Support/TurboGuard"
requests="$trial/user/Library/Application Support/TurboGuard/ipc"
# 分开模拟已向 launchd 注册和能够处理命令。只有运行中的进程返回匹配的回执。
respond_to_status(){
  local request id
  while [[ -d "$trial" ]]; do
    if [[ -f "$trial/running" ]]; then
      for request in "$requests"/cmd-*(N); do
        /usr/bin/grep -qx 'cmd=status' "$request" || continue
        id="${request##*cmd-}"
        /bin/rm -f "$request"
        printf 'id=%s\nok=false\nmessage=kext=unknown auto=1\n' "$id" > "$support/ipc/result-$id"
      done
    fi
    /bin/sleep 0.05
  done
}
respond_to_status &
responder=$!
trap 'kill "$responder" 2>/dev/null || true; wait "$responder" 2>/dev/null || true; /bin/rm -rf "$trial"' EXIT
/bin/cp Resources/Info.plist "$app/Contents/Info.plist"
/bin/cp /usr/bin/true "$app/Contents/MacOS/TurboGuard"
for major in 1 2; do
  /usr/bin/sed "s/static let version = .*/static let version = \"$major.0.0\"/" \
    CLI/Embedded.swift > "$trial/Embedded.swift"
  /usr/bin/swiftc "$trial"/{main,ops,Embedded}.swift CLI/Core.swift -o "$trial/cli-$major"
done

expect_failure(){
  local expected="$1"
  shift
  if "$@" >"$trial/result" 2>&1 || ! /usr/bin/grep -qF "$expected" "$trial/result"; then
    /bin/cat "$trial/result"
    exit 1
  fi
}

# 兼容旧日志已经截断的 UTF-8 首字节，后续完整行应可读。
/bin/mkdir -p "$trial/log"
printf '\200\n最新一行\n' > "$trial/log/turboguard.log"
"$trial/cli-1" logs | /usr/bin/grep -q "最新一行"
: > "$trial/log/turboguard.log"
"$trial/cli-1" logs | /usr/bin/grep -q "日志为空"
/bin/rm "$trial/log/turboguard.log"
/bin/mkdir "$trial/log/turboguard.log"
expect_failure "读取日志失败" "$trial/cli-1" logs
/bin/rmdir "$trial/log/turboguard.log"

/usr/libexec/PlistBuddy -c 'Set :CFBundleShortVersionString 1.0.0' "$app/Contents/Info.plist"
"$trial/cli-1" install --app "$app" >/dev/null
[[ -x "$cli" && -x "$trial/usr/local/sbin/turboguard-daemon" && -d "$installed" && -f "$trial/running" ]]
expect_failure "App 版本" "$trial/cli-2" install --app "$app"
[[ ! -e "$trial/stopped" ]]

# 远端版本必须有效且与菜单确认的目标一致，失败时保留原安装。
for marker in "" unavailable 2..0; do
  echo "$marker" > "$trial/version"
  expect_failure "无法解析 latest-version" "$cli" upgrade
done
printf 503 > "$trial/http-error"
expect_failure "无法获取最新版本" "$cli" upgrade
printf 404 > "$trial/http-error"
expect_failure "无法获取最新版本" "$cli" upgrade --expect-version 2.0.0
/bin/rm "$trial/http-error"
echo "v2.0.0" > "$trial/version"
expect_failure "用法" "$cli" upgrade --expect-version invalid
expect_failure "重新检查更新" "$cli" upgrade --expect-version 1.9.0
[[ ! -e "$trial/downloaded" && ! -e "$trial/stopped" ]]
/usr/bin/touch "$trial/wrong-version"
expect_failure "下载的 CLI 版本校验失败" "$cli" upgrade --expect-version 2.0.0
[[ -e "$trial/downloaded" && ! -e "$trial/stopped" ]]
/bin/rm "$trial/wrong-version"

# 准备 2.0.0。给旧安装加标记，确认失败后恢复的确实是原文件。
/usr/libexec/PlistBuddy -c 'Set :CFBundleShortVersionString 2.0.0' "$app/Contents/Info.plist"
/usr/bin/tar -czf "$trial/app.tar.gz" -C "$trial/source" TurboGuard.app
/usr/bin/touch "$installed/old"
echo old > "$trial/usr/local/sbin/turboguard-daemon"
for failure in post-fail lag; do
  /bin/rm -f "$trial/stopped"
  echo 8 > "$trial/$failure"
  expect_failure "升级失败" "$cli" upgrade
  [[ -e "$trial/stopped" && -e "$trial/running" && -e "$trial/registered" && -e "$installed/old" ]]
  /bin/rm -f "$trial/$failure"
done
for failure in fail-fetch fail-service fail-probe fail-cli; do
  /bin/rm -f "$trial/stopped"
  /usr/bin/touch "$trial/$failure"
  expect_failure "升级失败" "$cli" upgrade
  if [[ "$failure" == fail-probe ]]; then
    /usr/bin/grep -q "新服务未响应" "$trial/result"
  fi
  if [[ "$failure" == fail-fetch ]]; then
    [[ ! -e "$trial/stopped" ]]
  else
    [[ -e "$trial/stopped" ]]
  fi
  [[ "$("$cli" version)" == 1.0.0 && -f "$trial/running" && -f "$installed/old" ]]
  [[ "$(/bin/cat "$trial/usr/local/sbin/turboguard-daemon")" == old ]]
  /bin/rm "$trial/$failure"
done
"$cli" upgrade --expect-version 2.0.0 >/dev/null
[[ "$("$cli" version)" == 2.0.0 && -f "$trial/running" && ! -f "$installed/old" ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$installed/Contents/Info.plist")" == 2.0.0 ]]

# 旧版升级可能只换了 CLI。修复版本不一致后，再次检查应直接返回。
/usr/libexec/PlistBuddy -c 'Set :CFBundleShortVersionString 1.0.0' "$installed/Contents/Info.plist"
"$cli" upgrade >/dev/null
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$installed/Contents/Info.plist")" == 2.0.0 ]]
for missing in "$trial/usr/local/sbin/turboguard-daemon" "$trial/Library/LaunchDaemons/com.local.turboguard.plist" "$trial/running"; do
  /bin/rm "$missing"
  "$cli" upgrade >/dev/null
  [[ -f "$missing" && -f "$trial/running" ]]
done
/bin/rm -f "$trial/stopped"
"$cli" upgrade >/dev/null
[[ ! -e "$trial/stopped" ]]

# 旧版缺少版本文件时，无目标版本的升级仍可检查下载的 CLI。
/bin/rm -f "$trial/downloaded"
printf 404 > "$trial/http-error"
"$cli" upgrade >/dev/null
[[ -e "$trial/downloaded" && ! -e "$trial/stopped" ]]
/bin/rm "$trial/http-error"

# 一键安装在没有旧源码目录时也应成功退出。
/usr/bin/sed \
  -e 's|/usr/sbin/sysctl -n machdep.cpu.brand_string|/bin/echo Intel|' \
  -e "s|mktemp -d|/usr/bin/mktemp -d \"$trial/tmp/boot.XXXXXX\"|" \
  -e "s|/usr/bin/curl|\"$trial/fetch\"|" \
  -e 's|sudo -v|/usr/bin/true|' \
  -e "s|\$HOME/.local/share/TurboGuard|$trial/legacy|" \
  scripts/bootstrap.sh > "$trial/boot.sh"
if /usr/bin/grep -Eq 'sudo -v|/usr/bin/curl' "$trial/boot.sh"; then exit 1; fi
/bin/zsh "$trial/boot.sh" >/dev/null

for failure in fail-app still-running; do
  /usr/bin/touch "$trial/$failure"
  expect_failure "菜单栏 App" "$trial/cli-2" install --app "$app"
  expect_failure "菜单栏 App" "$cli" uninstall
  [[ -f "$trial/running" && -d "$installed" && -x "$trial/usr/local/sbin/turboguard-daemon" ]]
  /bin/rm "$trial/$failure"
done

# 后续失败时既要恢复原服务，也要保护接管前已有的备份。
legacy=("$trial/Library/LaunchDaemons/com.local.disable-turbo-boost.plist" "$trial/usr/local/sbin/disable-turbo-boost-boot")
for target in "$legacy[@]"; do
  echo live > "$target"
  echo earlier > "$target.disabled"
done
/usr/bin/touch "$trial/fail-cli"
expect_failure "管理员命令失败" "$trial/cli-2" install --app "$app"
for target in "$legacy[@]"; do
  [[ "$(<"$target")" == live && "$(<"$target.disabled")" == earlier ]]
done

worker="$trial/usr/local/sbin/turboguard-daemon"
echo old > "$worker"
/usr/bin/touch "$trial/old-unresponsive"
expect_failure "恢复失败" "$trial/cli-2" install --app "$app"
[[ -e "$trial/registered" && ! -e "$trial/running" ]]
/bin/rm "$trial/old-unresponsive"
/usr/bin/touch "$trial/running" "$trial/reject-rollback"
expect_failure "无法停止新服务" "$trial/cli-2" install --app "$app"
[[ "$(<"$worker")" != old && -e "$trial/running" ]]
/bin/rm "$trial/fail-cli" "$trial/reject-rollback"
"$cli" upgrade >/dev/null
for target in "$legacy[@]"; do
  copies=( "$target".disabled-*(N) )
  [[ "$(<"$target.disabled")" == earlier && "$(<"$copies[1]")" == live ]]
done

# 在最后提交 CLI 前终止临时安装器，下一次维护应该识别中断并清理其副本。
/usr/bin/touch "$trial/pause-cli"
"$trial/cli-2" install --app "$app" >/dev/null 2>&1 &
installer=$!
for _ in {1..200}; do
  [[ -e "$trial/switching" ]] && break
  /bin/sleep 0.05
done
[[ -e "$trial/switching" ]]
kill "$installer"
wait "$installer" 2>/dev/null || true
/bin/rm "$trial/pause-cli"
copies=( "$installed".backup-*(N) )
(( $#copies == 1 ))
/usr/bin/touch "$trial/keep-backups" "$worker.backup-manual"
expect_failure "备份清理失败" "$cli" upgrade
/bin/rm "$trial/keep-backups"
"$cli" upgrade >/dev/null
copies=( "$installed".backup-*(N) "$worker".backup-*(N) "$support"/.pending-install-*(N) )
[[ $#copies == 1 && "$copies[1]" == "$worker.backup-manual" ]]

"$cli" uninstall >/dev/null
# 首次安装失败后，下一次安装仍能读取旧配置。
/usr/bin/touch "$trial/fail-service"
expect_failure "加载失败" "$trial/cli-2" install --app "$app"
[[ ! -e "$support/config" && ! -e "$support/ipc" && ! -d "$requests" ]]
/bin/rm "$trial/fail-service"
/bin/mkdir -p "$requests:h"
echo AUTO_DISABLE=0 > "$requests:h/config"
"$trial/cli-2" install --app "$app" >/dev/null
[[ "$(<"$support/config")" == AUTO_DISABLE=0 ]]

# 卸载仅在确认服务已停止后清理。查询或停服失败时保留安装，部分删除后仍可重试。
/usr/bin/python3 - "$support" "$cli" <<'PY'
import fcntl, os, subprocess, sys
lock = os.open(sys.argv[1], os.O_RDONLY)
fcntl.flock(lock, fcntl.LOCK_EX)
result = subprocess.run([sys.argv[2], 'uninstall'], capture_output=True, text=True)
assert result.returncode != 0 and "另一个安装或卸载" in result.stderr
PY
for failure in fail-query fail-stop still-loaded; do
  /usr/bin/touch "$trial/$failure"
  if "$cli" uninstall > "$trial/result" 2>&1; then exit 1; fi
  [[ -f "$trial/running" && -x "$cli" && -d "$installed" && -f "$support/config" ]]
  [[ -x "$trial/usr/local/sbin/turboguard-daemon" && -f "$trial/Library/LaunchDaemons/com.local.turboguard.plist" ]]
  /bin/rm "$trial/$failure"
done
/usr/bin/touch "$trial/fail-remove"
expect_failure "管理员命令失败" "$cli" uninstall
[[ ! -e "$trial/registered" && -x "$cli" ]]
/bin/rm "$trial/fail-remove"
"$cli" uninstall >/dev/null
[[ ! -e "$cli" && ! -e "$installed" && ! -e "$support" ]]
