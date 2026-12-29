#!/bin/zsh
# 在临时仓库运行发布入口。用小型产物替代编译，gh 只返回测试数据并记录写入。
set -euo pipefail
root="${0:A:h:h}"
trial="$(/usr/bin/mktemp -d)"
trap '/bin/rm -rf "$trial"' EXIT
/bin/mkdir -p "$trial/bin" "$trial/repo"/{scripts,CLI}
cd "$trial/repo"

/bin/cp "$root/scripts/check-release.py" scripts/
/usr/bin/sed -e 's|/usr/bin/codesign|/usr/bin/true|g' -e "s|/usr/bin/lipo|$trial/bin/lipo|g" \
  "$root/scripts/release.sh" > scripts/release.sh
printf '#!/bin/zsh\necho x86_64\n' > "$trial/bin/lipo"
echo 1.2.3 > VERSION
echo build/ > .gitignore
echo fixture > CLI/Embedded.swift
printf '#!/bin/zsh\nexit 0\n' > scripts/check-paths.sh
printf '#!/bin/zsh\nif [[ "$TG_CASE" == tests ]]; then echo test-failed; exit 1; fi\n' > scripts/test.sh
/bin/cat > scripts/build.sh <<'BUILD'
#!/bin/zsh
set -eu
out=build
if [[ "${1:-}" == --release ]]; then out=build/release; fi
contents="$out/TurboGuard.app/Contents"
/bin/mkdir -p "$contents/MacOS"
/bin/cp /usr/bin/true "$contents/MacOS/TurboGuard"
printf '<plist><dict><key>CFBundleShortVersionString</key><string>1.2.3</string></dict></plist>\n' > "$contents/Info.plist"
/bin/cat > "$out/turboguard" <<'CLI'
#!/bin/zsh
case "$1" in
  version) echo 1.2.3 ;;
  help) echo "auto-disable uninstall" ;;
  *) exit 1 ;;
esac
CLI
/bin/chmod +x "$out/turboguard"
BUILD

/bin/cat > "$trial/bin/gh" <<'GH'
#!/bin/zsh
set -eu
log="${0:A:h:h}"
echo "$1 $2" >> "$log/calls"
if [[ "$1" == release ]]; then
  echo "$2" >> "$log/writes"
  /bin/cat > "$log/notes"
  [[ "$2" == create && "$3" == v1.2.3 && "$*" == *--verify-tag* ]]
  [[ -x "$4" && -s "$5" && "$(<"$6")" == 1.2.3 ]]
  exit 0
fi
[[ "$1" == api ]]
case "$2" in
  */commits/$TG_COMMIT/pulls)
    record="验收通过 $TG_HEAD"
    [[ "$TG_CASE" == stale ]] && record="验收通过 old"
    /bin/cat <<JSON
[{"number":1, "base":{"ref":"main"}, "head":{"sha":"$TG_HEAD"}, "body":"$record",
  "merged_at":"2026-01-02", "merge_commit_sha":"$TG_COMMIT"}]
JSON
    ;;
  */actions/workflows/ci.yml/runs\?*)
    result='"success"'
    state=completed
    finished=2026-01-01
    case "$2" in
      *event=pull_request*head_sha=$TG_HEAD*)
        event=pull_request
        sha="$TG_HEAD"
        [[ "$TG_CASE" == cancelled ]] && result='"cancelled"'
        [[ "$TG_CASE" == late ]] && finished=2026-01-03
        ;;
      *event=push*head_sha=$TG_COMMIT*branch=main*)
        event=push
        sha="$TG_COMMIT"
        if [[ "$TG_CASE" == pending ]]; then
          state=queued
          result=null
        fi
        ;;
      *) exit 2 ;;
    esac
    /bin/cat <<JSON
{"workflow_runs":[{"event":"$event", "head_sha":"$sha", "head_branch":"main",
  "status":"$state", "conclusion":$result, "updated_at":"$finished", "html_url":"ci"}]}
JSON
    ;;
  */git/commits/$TG_HEAD) echo '{"tree":{"sha":"accepted"}}' ;;
  */commits/main)
    tree=accepted
    [[ "$TG_CASE" == changed ]] && tree=other
    [[ "$TG_CASE" == behind ]] && TG_COMMIT=newer
    printf '{"sha":"%s","commit":{"tree":{"sha":"%s"}}}\n' "$TG_COMMIT" "$tree" ;;
  */releases\?*)
    if [[ "$TG_CASE" == published ]]; then
      echo '[[{"tag_name":"v1.2.3"}]]'
    else
      echo '[[]]'
    fi ;;
  */git/matching-refs/tags/v1.2.3)
    if [[ "$TG_CASE" == retry || "$TG_CASE" == conflict ]]; then
      echo '[{"ref":"refs/tags/v1.2.3"}]'
    else
      echo '[]'
    fi ;;
  */git/refs)
    echo tag >> "$log/writes"
    [[ "$*" == *ref=refs/tags/v1.2.3* && "$*" == *sha=$TG_COMMIT* ]] ;;
  */commits/refs/tags/v1.2.3)
    [[ "$TG_CASE" == conflict ]] && TG_COMMIT=other
    if [[ "$#" == 2 ]]; then
      printf '{"sha":"%s"}\n' "$TG_COMMIT"
    else
      echo "$TG_COMMIT"
    fi ;;
  *) exit 2 ;;
esac
GH
/bin/chmod +x scripts/*.sh "$trial"/bin/*
/usr/bin/git init -q -b main
/usr/bin/git add .
/usr/bin/git -c user.name=Test -c user.email=test@example.invalid -c commit.gpgsign=false commit -qm fixture
export TG_COMMIT="$(/usr/bin/git rev-parse HEAD)"
export TG_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa

run(){
  local scenario="$1"
  shift
  : > "$trial/writes"
  TG_CASE="$scenario" PATH="$trial/bin:/usr/bin:/bin:/usr/sbin:/sbin" ./scripts/release.sh "$@" > "$trial/result" 2>&1
}
failed(){
  /bin/cat "$trial/result" >&2
  echo "发布测试失败 $1" >&2
  exit 1
}
blocked(){
  if run "$1" --publish "${3:-v1.2.3}" || [[ -s "$trial/writes" ]]; then failed "$1"; fi
  /usr/bin/grep -qF "$2" "$trial/result" || failed "$1"
}

run preview || failed preview
[[ -x build/candidate/turboguard && ! -e "$trial/calls" ]] || failed offline
blocked version "VERSION" v1.2.4
for invalid in 1.2.03 9223372036854775808.0.0; do
  echo "$invalid" > VERSION
  blocked version "VERSION" "v$invalid"
done
printf '1.2.3\r\n' > VERSION
run preview || failed crlf
[[ "$(<build/candidate/latest-version)" == "1.2.3" ]] || failed normalise
/usr/bin/git restore VERSION
/usr/bin/git switch -q -c feature
blocked feature "请在 main 上发布"
/usr/bin/git switch -q main
/usr/bin/touch untracked
blocked dirty "工作区改动"
/bin/rm untracked
blocked tests test-failed
blocked cancelled "pull_request CI 尚未通过"
blocked late "合入后才完成"
blocked pending "push CI 尚未通过"
blocked stale "缺少最终提交的验收记录"
blocked changed "合入后的文件"
blocked behind "远端 main 不一致"
blocked published "已有 Release"
blocked conflict "指向其他提交"
run publish --publish v1.2.3 || failed publish
[[ "$(<"$trial/writes")" == $'tag\ncreate' ]] || failed publish
entry="$(/usr/bin/grep '^[(]tg_bootstrap=' "$root/README.md")"
/usr/bin/grep -qFx "    $entry" "$trial/notes" || failed bootstrap
run retry --publish v1.2.3 || failed retry
[[ "$(<"$trial/writes")" == create ]] || failed retry
