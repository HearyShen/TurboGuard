#!/bin/zsh
# 开发者用：编译 App → 打预编译分发包 → 发布到 GitHub Release
# 用法: ./scripts/release.sh [版本号，默认 v1.0.0]
set -euo pipefail

ROOT="${0:A:h:h}"
TAG="${1:-v1.0.0}"
ASSET="TurboGuard.tar.gz"
REPO="HearyShen/TurboGuard"

say(){ printf '\n==> %s\n' "$*"; }
die(){ printf '\n错误: %s\n' "$*" >&2; exit 1; }

command -v gh >/dev/null 2>&1 || die "需要 GitHub CLI (gh)"
gh auth status >/dev/null 2>&1 || die "请先 gh auth login"

cd "$ROOT"

say "编译 App（含静态检查）"
./scripts/check-paths.sh
./scripts/build.sh

say "打包预编译分发包"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
STAGE="$WORK/TurboGuard"
mkdir -p "$STAGE/build" "$STAGE/Daemon" "$STAGE/scripts"
cp -R build/TurboGuard.app "$STAGE/build/"
cp Daemon/turboguard-daemon.sh Daemon/com.local.turboguard.plist "$STAGE/Daemon/"
cp scripts/install.sh scripts/uninstall.sh "$STAGE/scripts/"
tar -czf "$WORK/$ASSET" -C "$WORK" TurboGuard

say "去掉隔离属性（下载的压缩包会带 quarantine）"
xattr -dr com.apple.quarantine "$WORK/$ASSET" 2>/dev/null || true
ls -lh "$WORK/$ASSET"

say "发布 Release $TAG"
if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
  gh release upload "$TAG" "$WORK/$ASSET" --clobber --repo "$REPO"
else
  gh release create "$TAG" "$WORK/$ASSET" --repo "$REPO" \
    --title "TurboGuard $TAG" \
    --notes "预编译菜单栏 App + root daemon。适用于 macOS 13+ 的 Intel Mac。

一句话安装：
curl -fsSL https://raw.githubusercontent.com/$REPO/main/scripts/bootstrap.sh | zsh

前提：已用 Turbo Boost Switcher 成功关闭过一次睿频（使其 KEXT 处于 staged 状态）。"
fi

say "完成: https://github.com/$REPO/releases/tag/$TAG"
