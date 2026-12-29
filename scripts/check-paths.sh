#!/bin/zsh
# 扫描 Swift 和 shell 源文件中引用的系统工具，确认它们在本机存在
# 防止把 /usr/bin/printf 误写成 /bin/printf 这类错误（macOS 上 /bin/printf 不存在）
set -uo pipefail

ROOT="${0:A:h:h}"
files=("$ROOT"/Daemon/*.sh "$ROOT"/tests/*.sh "$ROOT"/scripts/*.swift
       "$ROOT"/App/*.swift "$ROOT"/CLI/*.swift)
me="$(/usr/bin/basename "$0")"
for f in "$ROOT"/scripts/*.sh; do
  [[ "$(/usr/bin/basename "$f")" == "$me" ]] || files+=("$f")   # 排除自身
done
fail=0
found=0

for f in "${files[@]}"; do
  while IFS= read -r p; do
    found=$((found + 1))
    if [[ ! -e "$p" ]]; then
      printf '缺失: %s  (在 %s)\n' "$p" "${f#$ROOT/}"
      fail=1
    fi
  done < <(/usr/bin/grep -ohE '(^|[ ="'"'"'])/(usr/)?(bin|sbin)/[a-zA-Z0-9_-]+' "$f" \
           | /usr/bin/sed -E 's/^[^/]*//' | /usr/bin/sort -u)
done

if (( fail == 0 )); then
  printf '全部 %d 个绝对路径均存在 ✓\n' "$found"
else
  printf '存在缺失路径，请修正后再安装。\n' >&2
fi
exit $fail
