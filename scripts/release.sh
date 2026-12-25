#!/bin/zsh
# 开发者用：编译 App+CLI → 打分发包 → 发布到 GitHub Release
# 用法: ./scripts/release.sh [版本号，默认 v1.0.0]
# Release 资产：
#   turboguard             CLI 二进制（bootstrap 首次下载、upgrade 自更新）
#   TurboGuard.app.tar.gz  菜单栏 App（CLI install/upgrade 按需下载）
set -euo pipefail

ROOT="${0:A:h:h}"
REPO="HearyShen/TurboGuard"
# 版本号单一来源：VERSION 文件；命令行参数可覆盖
TAG="${1:-v$(cat "$ROOT/VERSION")}"

say(){ printf '\n==> %s\n' "$*"; }
die(){ printf '\n错误: %s\n' "$*" >&2; exit 1; }

command -v gh >/dev/null 2>&1 || die "需要 GitHub CLI (gh)"
gh auth status >/dev/null 2>&1 || die "请先 gh auth login"

cd "$ROOT"

say "编译 App + CLI（含静态检查）"
./scripts/check-paths.sh
./scripts/build.sh --release

say "准备发布资产"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cp build/release/turboguard "$WORK/turboguard"
# App 单独打包，CLI install 解压后复制到 /Applications
tar -czf "$WORK/TurboGuard.app.tar.gz" -C build/release TurboGuard.app
xattr -dr com.apple.quarantine "$WORK/turboguard" "$WORK/TurboGuard.app.tar.gz" 2>/dev/null || true
# latest-version：供 CLI upgrade 先比对版本，已是最新则跳过重装
cat "$ROOT/VERSION" > "$WORK/latest-version"
ls -lh "$WORK"/turboguard "$WORK"/TurboGuard.app.tar.gz "$WORK"/latest-version

say "发布 Release $TAG"
ASSETS=("$WORK/turboguard" "$WORK/TurboGuard.app.tar.gz" "$WORK/latest-version")
if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
  # 覆盖更新全部资产
  for a in "${ASSETS[@]}"; do
    gh release upload "$TAG" "$a" --clobber --repo "$REPO"
  done
  # 清理旧架构遗留资产（若存在）
  gh release delete-asset "$TAG" TurboGuard.tar.gz --repo "$REPO" >/dev/null 2>&1 || true
else
  gh release create "$TAG" "${ASSETS[@]}" --repo "$REPO" \
    --title "TurboGuard $TAG" \
    --notes "Intel Mac 睿频管理工具：菜单栏 App + turboguard CLI。适用于 macOS 13+。

一句话安装（下载 CLI → CLI 自行安装 App 与 daemon）：
curl -fsSL https://raw.githubusercontent.com/$REPO/main/scripts/bootstrap.sh | zsh

安装后：
  turboguard status          查看睿频状态
  turboguard disable|enable  禁用/恢复睿频
  turboguard auto-disable on|off  开关自动禁用
  turboguard upgrade         升级到最新版
  turboguard uninstall       彻底卸载（含 CLI 自身）

前提：已用 Turbo Boost Switcher 成功关闭过一次睿频（使其 KEXT 处于 staged 状态）。"
fi

say "完成: https://github.com/$REPO/releases/tag/$TAG"
