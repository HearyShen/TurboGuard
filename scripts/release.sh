#!/bin/zsh
# ./scripts/release.sh --dry-run         离线构建和验证候选包（默认）
# ./scripts/release.sh --publish vX.Y.Z  维护者在 main 上发布已验收版本
set -euo pipefail

ROOT="${0:A:h:h}"
REPO="HearyShen/TurboGuard"
cd "$ROOT"

say(){ printf '\n==> %s\n' "$*"; }
die(){ printf '\n错误: %s\n' "$*" >&2; exit 1; }

version="$(/usr/bin/python3 - <<'PY'
from pathlib import Path
import sys
parts = Path("VERSION").read_text().strip().split(".")
if len(parts) != 3:
    sys.exit(1)
for part in parts:
    if not part.isascii() or not part.isdecimal() or len(part) > 19:
        sys.exit(1)
    if str(int(part)) != part or int(part) > sys.maxsize:
        sys.exit(1)
print(".".join(parts))
PY
)" || die "请检查 VERSION 中的版本号"
TAG="v$version"
mode="${1:---dry-run}"
case "$mode" in
  --dry-run) (( $# <= 1 )) || die "用法: ./scripts/release.sh --dry-run" ;;
  --publish) [[ $# == 2 && "$2" == "$TAG" ]] || die "发布参数必须与 VERSION 一致: --publish $TAG" ;;
  *) die "用法: ./scripts/release.sh [--dry-run | --publish $TAG]" ;;
esac

check_main(){
  local changes
  [[ "$(/usr/bin/git branch --show-current)" == main ]] || die "请在 main 上发布"
  [[ "$(/usr/bin/git rev-parse HEAD)" == "$1" ]] || die "构建期间 HEAD 已变化"
  changes="$(/usr/bin/git status --porcelain --untracked-files=all)"
  [[ -z "$changes" ]] || die "请先提交或移走工作区改动"
}

if [[ "$mode" == --publish ]]; then
  commit="$(/usr/bin/git rev-parse HEAD)"
  check_main "$commit"
  command -v gh >/dev/null || die "发布需要 GitHub CLI (gh)"

  # 在目标提交的独立副本上走完整演练，上传本次核验的文件。
  source_dir="$(/usr/bin/mktemp -d)"
  trap '/bin/rm -rf "$source_dir"' EXIT
  /usr/bin/git archive "$commit" | /usr/bin/tar -x -C "$source_dir"
  "$source_dir/scripts/release.sh" --dry-run
  assets="$source_dir/build/candidate"
  [[ "$(/usr/bin/lipo -archs "$assets/turboguard")" == x86_64 ]] || die "正式发布需要 Intel x86_64 产物"
  /usr/bin/cmp -s "$source_dir/CLI/Embedded.swift" CLI/Embedded.swift || die "请提交重新生成的 CLI/Embedded.swift"

  say "核对验收提交、PR CI 与 main CI"
  tag_state="$(/usr/bin/python3 "$source_dir/scripts/check-release.py" "$REPO" "$TAG" "$commit")"
  check_main "$commit"
  if [[ "$tag_state" == new ]]; then
    gh api "repos/$REPO/git/refs" -f ref="refs/tags/$TAG" -f sha="$commit" --silent
  fi
  [[ "$(gh api "repos/$REPO/commits/refs/tags/$TAG" --jq .sha)" == "$commit" ]] || die "远端 tag 未指向已验证提交"

  say "发布 Release $TAG"
  gh release create "$TAG" "$assets/turboguard" "$assets/TurboGuard.app.tar.gz" "$assets/latest-version" \
    --repo "$REPO" --verify-tag --title "TurboGuard $TAG" --notes-file - <<NOTES
Intel Mac 睿频管理工具，包含菜单栏 App 和 turboguard CLI，适用于 macOS 13+。

### 一句话安装

请先用 Turbo Boost Switcher 成功关闭一次睿频，使 KEXT 处于 staged 状态。

    (tg_bootstrap=\$(/usr/bin/curl -fsSL --max-time 60 https://raw.githubusercontent.com/$REPO/main/scripts/bootstrap.sh) && [[ -n "\$tg_bootstrap" ]] && /bin/zsh -c "\$tg_bootstrap")

### 安装后

    turboguard status               查看睿频状态
    turboguard disable|enable       禁用/恢复睿频
    turboguard auto-disable on|off  开关自动禁用
    turboguard upgrade              升级到最新版
    turboguard uninstall            彻底卸载（含 CLI 自身）

[变更记录](https://github.com/$REPO/blob/$commit/CHANGELOG.md)
NOTES
  exit 0
fi

commit="$(/usr/bin/git rev-parse --verify HEAD 2>/dev/null || true)"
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
printf '%s\n' "$version" > "$WORK/latest-version"

./scripts/test.sh

say "解包检查签名、版本和 CLI 基本功能"
/usr/bin/tar -xzf "$WORK/TurboGuard.app.tar.gz" -C "$WORK"
app="$WORK/TurboGuard.app"
[[ -x "$WORK/turboguard" && -x "$app/Contents/MacOS/TurboGuard" ]] || die "缺少可执行文件"
/usr/bin/codesign --verify --deep --strict "$app"
/usr/bin/codesign --verify --strict "$WORK/turboguard"
app_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
[[ "$app_version" == "$version" && "$(<"$WORK/latest-version")" == "$version" ]] || die "App 或 latest-version 版本不符"
arch="$(/usr/bin/lipo -archs "$WORK/turboguard")"
[[ "$(/usr/bin/lipo -archs "$app/Contents/MacOS/TurboGuard")" == "$arch" ]] || die "App 和 CLI 架构不一致"

cli="$WORK/turboguard"
if [[ "$arch" != "$(/usr/bin/uname -m)" ]]; then
  # 交叉编译时在本机架构上做命令冒烟，Intel 产物仍需在目标机器上验收。
  ./scripts/build.sh
  cli="build/turboguard"
fi
[[ "$("$cli" version)" == "$version" ]] || die "CLI 版本不符"
help_text="$("$cli" help)"
[[ "$help_text" == *auto-disable* && "$help_text" == *uninstall* ]] || die "CLI 帮助缺少必要命令"

/bin/rm -rf build/candidate
/bin/mv "$WORK" build/candidate
say "离线验证通过 $TAG ($arch)，本地候选包位于 build/candidate/"
if [[ -n "$commit" ]]; then
  changes="$(/usr/bin/git status --porcelain)"
  if [[ "$(/usr/bin/git rev-parse HEAD)" == "$commit" && -z "$changes" ]]; then
    echo "候选提交 $commit"
  else
    echo "请在提交改动后重新验证，记录最终候选提交。"
  fi
fi
