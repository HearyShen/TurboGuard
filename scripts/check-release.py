"""只读核对 GitHub 记录，成功时告诉 release.sh 是否需要创建 tag。"""

import json
import subprocess
import sys


def api(repo, path, *options):
    command = ["gh", "api", f"repos/{repo}/{path}", *options]
    return json.loads(subprocess.check_output(command))


def belongs_to_pr(run, pr):
    # 同一个 SHA 可以先后用于不同 PR。删除分支后 GitHub 可能返回空关联列表。
    created = run.get("created_at")
    if not created or not pr["created_at"] <= created <= pr["merged_at"]:
        return False
    links = run.get("pull_requests") or []
    if links:
        return any(link["number"] == pr["number"] for link in links)
    head = pr["head"]
    repo_id = (head.get("repo") or {}).get("id")
    return (repo_id is not None and (run.get("head_repository") or {}).get("id") == repo_id
            and run.get("head_branch") == head["ref"])


def pr_run_at_merge(repo, runs, pr):
    # 同一次运行重跑后，GitHub 的默认记录指向最新 attempt。
    candidates = []
    for run in runs:
        if not belongs_to_pr(run, pr):
            continue
        created = run["created_at"]
        while run["run_attempt"] > 1 and (
            not run.get("run_started_at") or run["run_started_at"] > pr["merged_at"]
        ):
            run = api(repo, f"actions/runs/{run['id']}/attempts/{run['run_attempt'] - 1}")
        started = run.get("run_started_at") or created
        if pr["created_at"] <= started <= pr["merged_at"]:
            candidates.append((started, run))
    if not candidates:
        sys.exit(f"找不到 PR #{pr['number']} 在合入前的 CI 记录")
    return max(candidates, key=lambda item: item[0])[1]


def check_ci(repo, event, sha, pr=None):
    query = f"event={event}&head_sha={sha}&per_page=100"
    if event == "push":
        query += "&branch=main"
    runs = api(repo, f"actions/workflows/ci.yml/runs?{query}")["workflow_runs"]
    if not runs:
        sys.exit(f"找不到 {event} CI 记录，提交 {sha}")
    run = pr_run_at_merge(repo, runs, pr) if pr else runs[0]
    if run["head_sha"] != sha or run["event"] != event:
        sys.exit(f"{event} CI 与目标提交不匹配")
    if event == "push" and run["head_branch"] != "main":
        sys.exit("请核对 main 分支的 CI 记录")
    if run["status"] != "completed" or run["conclusion"] != "success":
        sys.exit(f"{event} CI 尚未通过，见 {run['html_url']}")
    if pr:
        path = f"actions/runs/{run['id']}/attempts/{run['run_attempt']}/jobs?per_page=100"
        jobs = api(repo, path)["jobs"]
        checks = [job for job in jobs if job["name"] == "Build and test on macOS"]
        if not checks or any(job["head_sha"] != sha or job["conclusion"] != "success"
                             or not job["completed_at"] for job in checks):
            sys.exit("未找到对应提交的成功 macOS 作业")
        if any(job["completed_at"] < pr["created_at"] for job in checks):
            sys.exit("macOS 作业早于本次 PR")
        if any(job["completed_at"] > pr["merged_at"] for job in checks):
            sys.exit(f"PR CI 在合入后才完成，见 {run['html_url']}")


def check_acceptance(repo, pr):
    # 个人项目由仓库所有者自审并合入；GitHub 不允许作者批准自己的 PR，
    # 因此核对合入前的验收记录与正文最后编辑时间，不要求 GitHub 审批记录。
    query = """
    query($owner: String!, $name: String!, $number: Int!) {
      repository(owner: $owner, name: $name) {
        pullRequest(number: $number) {
          createdAt lastEditedAt headRefOid body
        }
      }
    }
    """
    owner, name = repo.split("/")
    command = ["gh", "api", "graphql", "-f", f"query={query}", "-f", f"owner={owner}",
               "-f", f"name={name}", "-F", f"number={pr['number']}"]
    details = json.loads(subprocess.check_output(command))["data"]["repository"]["pullRequest"]
    head = pr["head"]["sha"]
    if details["headRefOid"] != head or f"验收通过 {head}" not in details["body"].splitlines():
        sys.exit(f"PR #{pr['number']} 缺少最终提交的验收记录，见 CONTRIBUTING.md")
    if (details["lastEditedAt"] or details["createdAt"]) > pr["merged_at"]:
        sys.exit("PR 正文在合入后修改，无法确认合入前验收记录")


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
    check_ci(repo, "pull_request", head, pr)
    check_ci(repo, "push", commit)

    # PR 的分支可能已删除。比较 Git 树也能覆盖 squash 合并后的提交。
    check_acceptance(repo, pr)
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
