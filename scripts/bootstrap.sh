#!/bin/zsh
# TurboGuard 一句话安装入口
#   curl -fsSL https://raw.githubusercontent.com/HearyShen/TurboGuard/main/scripts/bootstrap.sh | zsh
# 优先下载 GitHub Release 的预编译包（无需 git / swiftc）；失败则回退到源码编译。
set -euo pipefail

REPO_RAW="https://raw.githubusercontent.com/HearyShen/TurboGuard/main"
RELEASE_URL="https://github.com/HearyShen/TurboGuard/releases/latest/download/TurboGuard.tar.gz"
REPO_GIT="https://github.com/HearyShen/TurboGuard.git"
DEST="$HOME/.local/share/TurboGuard"

say(){ printf '\n==> %s\n' "$*"; }
die(){ printf '\n错误: %s\n' "$*" >&2; exit 1; }

[[ "$(uname -s)" == "Darwin" ]] || die "仅支持 macOS"
/usr/sbin/sysctl -n machdep.cpu.brand_string 2>/dev/null | /usr/bin/grep -qi intel || die "此方案仅适用于 Intel Mac"

say "准备目录: $DEST"
mkdir -p "$HOME/.local/share"

need_install(){
  cd "$DEST"
  say "安装 daemon 与菜单栏 App（会请求管理员权限）"
  ./scripts/install.sh

  cat <<EOF

安装完成 ✓
  - 从 Launchpad 或「应用程序」打开 TurboGuard 即可看到菜单栏图标
  - 卸载 daemon: $DEST/scripts/uninstall.sh
  - 程序位置: $DEST
EOF
}

install_from_release(){
  say "尝试下载预编译包（无需命令行工具链）"
  local tmp
  tmp="$(mktemp)"
  if ! /usr/bin/curl -fsSL --max-time 60 "$RELEASE_URL" -o "$tmp"; then
    /bin/rm -f "$tmp"
    return 1
  fi
  # 校验是 gzip 包，避免把错误页当成功
  /usr/bin/file "$tmp" 2>/dev/null | /usr/bin/grep -qi gzip || { /bin/rm -f "$tmp"; return 1; }

  /bin/rm -rf "$DEST"
  mkdir -p "$DEST"
  /usr/bin/tar -xzf "$tmp" -C "$DEST" --strip-components=1
  /bin/rm -f "$tmp"

  # 去隔离属性，避免 Gatekeeper 拦截 ad-hoc 签名的 App
  /usr/bin/xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || true

  [[ -f "$DEST/scripts/install.sh" ]] || return 1
  [[ -d "$DEST/build/TurboGuard.app" ]] || return 1
  say "预编译包就绪 ✓"
  return 0
}

install_from_source(){
  say "回退到源码编译（需要 Xcode Command Line Tools）"
  command -v swiftc >/dev/null 2>&1 || die "缺少 swiftc：请先 xcode-select --install，或检查网络后重试以使用预编译包"
  if [[ -d "$DEST/.git" ]]; then
    git -C "$DEST" pull --ff-only
  else
    [[ -e "$DEST" ]] && die "$DEST 已存在但不是 git 仓库，请手动处理后重试"
    git clone --depth 1 "$REPO_GIT" "$DEST"
  fi
  cd "$DEST"
  ./scripts/check-paths.sh
  ./scripts/build.sh
}

if install_from_release; then
  need_install
else
  say "预编译包不可用，检查网络或该 Release 是否存在"
  install_from_source
  need_install
fi
