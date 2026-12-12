#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
APP="$ROOT/build/TurboGuard.app"
CONTENTS="$APP/Contents/MacOS"

echo "==> 编译 SwiftUI App"
mkdir -p "$CONTENTS"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"

swiftc -parse-as-library -O \
  "$ROOT/App/main.swift" \
  "$ROOT/App/StatusBarView.swift" \
  "$ROOT/App/TurboGuardService.swift" \
  "$ROOT/App/Constants.swift" \
  -o "$CONTENTS/TurboGuard"

echo "==> ad-hoc 签名"
codesign --force --sign - "$APP"

echo "==> 完成: $APP"
