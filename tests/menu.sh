#!/bin/zsh
# 在临时目录验证真实文件事件和菜单生成的终端脚本。
set -euo pipefail
cd "${0:A:h:h}"
trial="$(/usr/bin/mktemp -d)"
trial="${trial:A}"
trap '/bin/rm -rf "$trial"' EXIT
/bin/mkdir -p "$trial/root/ipc"
/usr/bin/sed \
  -e "s|NSHomeDirectory() + \"/Library/Application Support/TurboGuard\"|\"$trial/user\"|" \
  -e "s|\"/Library/Application Support/TurboGuard\"|\"$trial/root\"|" \
  -e "s|/usr/local/bin/turboguard|$trial/cli|" \
  App/Constants.swift > "$trial/Constants.swift"
/usr/bin/sed \
  -e '/^        cleanupStaleUpgradeScripts()/d' -e '/^        loadCachedUpdate()/d' \
  -e '/^        backgroundCheck = Task/d' -e 's|/usr/bin/kmutil|/usr/bin/false|g' \
  -e "s|/usr/bin/open |$trial/opener |g" -e '/read -k 1/d' \
  App/TurboGuardService.swift > "$trial/Service.swift"
if /usr/bin/grep -Eq 'NSHomeDirectory|"/Library/|/usr/local/bin/|/usr/bin/open |/usr/bin/kmutil|backgroundCheck = Task' "$trial"/*.swift; then
  echo "测试副本的系统路径或后台请求未隔离" >&2
  exit 1
fi

/bin/cat > "$trial/MenuTests.swift" <<'SWIFT'
import Foundation

@main @MainActor struct MenuTests {
    static func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        fatalError("等待菜单状态超时")
    }

    static func main() async throws {
        let fm = FileManager.default
        let file = Constants.stateFile
        try "kext=on\n".write(toFile: file, atomically: false, encoding: .utf8)
        let service = TurboGuardService()
        try "kext=off\n".write(toFile: file, atomically: false, encoding: .utf8)
        try await waitFor { service.state.kextLoaded == false }
        try fm.removeItem(atPath: file)
        try "kext=on\n".write(toFile: file, atomically: true, encoding: .utf8)
        try await waitFor { service.state.kextLoaded == true }
        for state in ["off", "on"] {
            try "kext=\(state)\n".write(toFile: file, atomically: false, encoding: .utf8)
            try await waitFor { service.state.kextLoaded == (state == "on") }
        }

        try fm.removeItem(atPath: Constants.ipcDir)
        let first = Task { await service.send("enable") }
        try await waitFor { service.busy }
        await service.send("disable")
        let files = try fm.contentsOfDirectory(atPath: Constants.ipcDir)
        precondition(files.count == 1 && service.busy)
        let id = files[0].dropFirst(4)
        try "id=\(id)\nok=true\nmessage=ok\n".write(
            toFile: Constants.rootIPC + "/result-\(id)", atomically: true, encoding: .utf8)
        await first.value
        precondition(!service.busy && service.lastMessage.isEmpty)
        let script = TurboGuardService.upgradeScript(version: "1.2.3")
        try script.write(toFile: CommandLine.arguments[1], atomically: true, encoding: .utf8)
    }
}
SWIFT
/usr/bin/swiftc -parse-as-library "$trial"/*.swift CLI/Core.swift -o "$trial/menu-tests"
"$trial/menu-tests" "$trial/template"

/bin/cat > "$trial/cli" <<'CLI'
#!/bin/zsh
case "$1" in
  help) echo --expect-version ;;
  upgrade) [[ "$2" == --expect-version && "$3" == 1.2.3 ]] ;;
  version) echo 1.2.3 ;;
  *) exit 2 ;;
esac
CLI
printf '#!/bin/zsh\nexit "$open_result"\n' > "$trial/opener"
/bin/chmod +x "$trial/cli" "$trial/opener"
for expected in 0 1; do
  /bin/cp "$trial/template" "$trial/upgrade.command"
  rc=0
  open_result="$expected" /bin/zsh "$trial/upgrade.command" > "$trial/output" || rc=$?
  [[ "$rc" == "$expected" && ! -e "$trial/upgrade.command" ]]
  if (( rc )); then /usr/bin/grep -q "手动打开" "$trial/output"; fi
done
