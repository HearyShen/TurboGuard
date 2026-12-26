"""只读核对 GitHub 记录，成功时告诉 release.sh 是否需要创建 tag。"""

import json
import subprocess
import sys


def api(repo, path, *options):
    command = ["gh", "api", f"repos/{repo}/{path}", *options]
    return json.loads(subprocess.check_output(command))


def check_ci(repo, event, sha, merged_at=None):
    query = f"event={event}&head_sha={sha}&per_page=1"
    if event == "push":
        query += "&branch=main"
    runs = api(repo, f"actions/workflows/ci.yml/runs?{query}")["workflow_runs"]
    if not runs:
        sys.exit(f"找不到 {event} CI 记录，提交 {sha}")
    run = runs[0]
    if run["head_sha"] != sha or run["event"] != event:
        sys.exit(f"{event} CI 与目标提交不匹配")
    if event == "push" and run["head_branch"] != "main":
        sys.exit("请核对 main 分支的 CI 记录")
    if run["status"] != "completed" or run["conclusion"] != "success":
        sys.exit(f"{event} CI 尚未通过，见 {run['html_url']}")
    if merged_at and run["updated_at"] > merged_at:
        sys.exit(f"PR CI 在合入后才完成，见 {run['html_url']}")


def check_release(repo, tag, commit):
    pulls = api(repo, f"commits/{commit}/pulls")
    merged = [
        pr for pr in pulls
        if pr["base"]["ref"] == "main" and pr["merged_at"] and pr["merge_commit_sha"] == commit
    ]
    if len(merged) != 1:
        sys.exit("请从合入 main 的发布 PR 发版")
    pr = merged[0]
    head = pr["head"]["sha"]
    check_ci(repo, "pull_request", head, pr["merged_at"])
    check_ci(repo, "push", commit)

    # PR 的分支可能已删除。比较 Git 树也能覆盖 squash 合并后的提交。
    if f"验收通过 {head}" not in (pr["body"] or "").splitlines():
        sys.exit(f"PR #{pr['number']} 缺少最终提交的验收记录，见 CONTRIBUTING.md")
    accepted_tree = api(repo, f"git/commits/{head}")["tree"]["sha"]

    pages = api(repo, "releases?per_page=100", "--paginate", "--slurp")
    if any(release["tag_name"] == tag for page in pages for release in page):
        sys.exit(f"{tag} 已有 Release 或草稿，请先核对已有资产")
    refs = api(repo, f"git/matching-refs/tags/{tag}")
    exists = any(ref["ref"] == f"refs/tags/{tag}" for ref in refs)
    if exists and api(repo, f"commits/refs/tags/{tag}")["sha"] != commit:
        sys.exit(f"{tag} 已指向其他提交")

    main = api(repo, "commits/main")
    if main["sha"] != commit:
        sys.exit("本地 HEAD 与远端 main 不一致")
    if main["commit"]["tree"]["sha"] != accepted_tree:
        sys.exit("合入后的文件与已验收提交不同，请同步 main 并重新验收")
    return "existing" if exists else "new"


if __name__ == "__main__":
    try:
        print(check_release(*sys.argv[1:]))
    except subprocess.CalledProcessError:
        sys.exit("无法读取 GitHub 发布记录，请检查网络和 gh 登录状态")
