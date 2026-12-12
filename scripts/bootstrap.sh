#!/bin/zsh
# TurboGuard 一句话安装入口
#   curl -fsSL https://raw.githubusercontent.com/HearyShen/TurboGuard/main/scripts/bootstrap.sh | zsh
set -euo pipefail

REPO="https://github.com/HearyShen/TurboGuard.git"
DEST="$HOME/.local/share/TurboGuard"

say(){ printf '\n==> %s\n' "$*"; }
die(){ printf '\n错误: %s\n' "$*" >&2; exit 1; }

[[ "$(uname -s)" == "Darwin" ]] || die "仅支持 macOS"

say "准备目录: $DEST"
mkdir -p "$HOME/.local/share"

if [[ -d "$DEST/.git" ]]; then
  say "已安装，更新到最新版"
  git -C "$DEST" pull --ff-only
else
  say "克隆仓库"
  [[ -e "$DEST" ]] && die "$DEST 已存在但不是 git 仓库，请手动处理后重试"
  git clone --depth 1 "$REPO" "$DEST"
fi

cd "$DEST"

say "检查工具链"
command -v swiftc >/dev/null 2>&1 || die "缺少 swiftc，请安装 Xcode Command Line Tools: xcode-select --install"
/usr/sbin/sysctl -n machdep.cpu.brand_string 2>/dev/null | /usr/bin/grep -qi intel || die "此方案仅适用于 Intel Mac"

say "静态检查 + 编译"
./scripts/check-paths.sh
./scripts/build.sh

say "安装 daemon 与菜单栏 App（会请求管理员权限）"
./scripts/install.sh

cat <<EOF

安装完成 ✓
  - 从 Launchpad 或「应用程序」打开 TurboGuard 即可看到菜单栏图标
  - 卸载 daemon: $DEST/scripts/uninstall.sh
  - 源码位置: $DEST
EOF
