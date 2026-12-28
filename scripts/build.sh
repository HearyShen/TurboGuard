#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
TG_BUILD="$ROOT/build"
TG_ARCH="$(/usr/bin/uname -m)"
if [[ "${1:-}" == "--release" ]]; then
  # 发布包始终给 Intel Mac 使用，单独输出以保留本机 CLI 供开发和 CI 运行。
  TG_BUILD="$TG_BUILD/release"
  TG_ARCH=x86_64
fi
TG_MIN_OS="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$ROOT/Resources/Info.plist")"
TG_TARGET="$TG_ARCH-apple-macosx$TG_MIN_OS"
APP="$TG_BUILD/TurboGuard.app"
CONTENTS="$APP/Contents/MacOS"
CLI_BIN="$TG_BUILD/turboguard"

echo "==> 编译 SwiftUI App"
# 签名前重建本次目标的 bundle，避免把上一次构建中已删除的资源一起打包。
/bin/rm -rf "$APP"
mkdir -p "$CONTENTS" "$APP/Contents/Resources"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
# 版本号单一来源：VERSION 文件，注入 Info.plist
VER="$(tr -d '[:space:]' < "$ROOT/VERSION")"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VER" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $VER" "$APP/Contents/Info.plist"

/usr/bin/swiftc -target "$TG_TARGET" -parse-as-library -O \
  "$ROOT/App/main.swift" \
  "$ROOT/App/StatusBarView.swift" \
  "$ROOT/App/TurboGuardService.swift" \
  "$ROOT/App/Constants.swift" \
  "$ROOT/CLI/Core.swift" \
  -o "$CONTENTS/TurboGuard"

echo "==> ad-hoc 签名 App"
codesign --force --sign - "$APP"

echo "==> 生成内嵌资源（daemon 模板 + plist）"
# 把两个资源文件编码成 Swift 常量，编译进 CLI，运行时不依赖源码目录
/usr/bin/python3 - "$ROOT" <<'PY'
import sys, base64, pathlib
root = pathlib.Path(sys.argv[1])
daemon = (root / "Daemon/turboguard-daemon.sh").read_text()
plist = (root / "Daemon/com.local.turboguard.plist").read_text()
version = (root / "VERSION").read_text().strip()
d = base64.b64encode(daemon.encode()).decode()
p = base64.b64encode(plist.encode()).decode()
src = f'''// 由 scripts/build.sh 自动生成，勿手改
import Foundation

enum Embedded {{
    static let version = "{version}"
    static let daemonScript = String(data: Data(base64Encoded: "{d}")!, encoding: .utf8)!
    static let plist = String(data: Data(base64Encoded: "{p}")!, encoding: .utf8)!
}}
'''
(root / "CLI/Embedded.swift").write_text(src)
PY

echo "==> 编译 turboguard CLI"
/usr/bin/swiftc -target "$TG_TARGET" -O \
  "$ROOT/CLI/main.swift" \
  "$ROOT/CLI/ops.swift" \
  "$ROOT/CLI/Core.swift" \
  "$ROOT/CLI/Embedded.swift" \
  -o "$CLI_BIN"
codesign --force --sign - "$CLI_BIN"

for binary in "$CONTENTS/TurboGuard" "$CLI_BIN"; do
  actual_arch="$(/usr/bin/lipo -archs "$binary")"
  actual_os="$(/usr/bin/vtool -show-build "$binary" | /usr/bin/awk '$1 == "minos" {print $2}')"
  if [[ "$actual_arch" != "$TG_ARCH" || "$actual_os" != "$TG_MIN_OS" ]]; then
    echo "$binary 构建目标不符，期望 $TG_TARGET，实际 $actual_arch macOS $actual_os" >&2
    exit 1
  fi
done
echo "==> App 和 CLI 构建目标已验证 $TG_TARGET"

echo "==> 完成"
echo "  App: $APP"
echo "  CLI: $CLI_BIN ($(du -h "$CLI_BIN" | awk '{print $1}'))"
