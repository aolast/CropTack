"""Build the two release metadata files from the published baseline and a fixed main commit."""
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys

from commits import eligible_at, git, release_plan


def due(release, head, now=None):
    eligible = eligible_at(release["published_at"])
    if (now or datetime.now(timezone.utc)) < eligible:
        print(f"Next regular release eligible at {eligible.isoformat()}")
        return None
    tag = release["tag_name"]
    current = plistlib.loads(git("show", f"{head}:Info.plist").encode())
    if "v" + current["CFBundleShortVersionString"] != tag:
        print("Version on main differs from the latest public release. Check the existing release run.")
        return None
    plan = release_plan(tag, head)
    if plan and git("tag", "--list", plan.tag).strip():
        raise ValueError(f"{plan.tag} already exists. Check the original release run.")
    return plan


def metadata(plan, head):
    info = plistlib.loads(git("show", f"{head}:Info.plist").encode())
    if ("v" + info["CFBundleShortVersionString"] != plan.previous
            or int(info["CFBundleVersion"]) + 1 != plan.build):
        raise ValueError("Version or build on main has changed since the previous release")
    info["CFBundleShortVersionString"] = plan.version
    info["CFBundleVersion"] = str(plan.build)
    history = git("show", f"{head}:CHANGELOG.md")
    first = re.search(r"^## (.+)$", history, re.M)
    if not first or "v" + first[1] != plan.previous:
        raise ValueError("The first changelog section must match the previous release")
    history = history[:first.start()] + plan.notes + "\n" + history[first.start():]
    return {"Info.plist": plistlib.dumps(info, sort_keys=False), "CHANGELOG.md": history.encode()}


def prepare(plan, head):
    if git("rev-parse", "HEAD").strip() != head or git("status", "--porcelain"):
        raise ValueError("Expected a clean checkout of the selected main commit")
    files = metadata(plan, head)
    for name in files:
        if not Path(name).is_file() or Path(name).is_symlink():
            raise ValueError(f"Expected a regular file: {name}")
    for name, content in files.items():
        Path(name).write_bytes(content)
    git("add", "--", *files)
    git("diff", "--cached", "--check")
    if set(git("diff", "--cached", "--name-only").splitlines()) != set(files):
        raise ValueError("Expected changes only to Info.plist and CHANGELOG.md")
    return git("write-tree").strip()


def summary(plan, head):
    items = [
        f"{plan.previous} → {plan.tag} · Build {plan.build}",
        f"main @ {head}",
        "",
        plan.notes,
        "请核对更新说明、实机回归、Vision 识别和性能测试结果。",
    ]
    if plan.breaking:
        items.append("含不兼容变更，请核对升级路径和迁移说明。")
    if plan.homepage == "update":
        items.append(f"官网需要更新。请确认 codex/pages-{plan.version} 已同步中英文介绍和受影响的演示。")
    elif plan.homepage == "review":
        items.append("请核对官网中英文介绍和演示是否需要同步更新。")
    return "\n".join(items)


def api(path):
    return json.loads(subprocess.check_output(["gh", "api", "repos/aolast/CropTack/" + path]))


def approved(reviews, owner):
    return any(review["state"] == "approved" and review["user"]["id"] == owner
               and any(env["name"] == "release-tag" for env in review["environments"])
               for review in reviews)


def run():
    if (os.environ["GITHUB_REPOSITORY_ID"] != "1495987929" or os.environ["GITHUB_REF"] != "refs/heads/main"
            or os.environ["GITHUB_EVENT_NAME"] not in ("schedule", "workflow_dispatch")):
        raise ValueError("Expected the official main branch")
    head = os.environ["GITHUB_SHA"]
    expected = os.environ.get("REVIEWED_TREE")
    if head != api("commits/main")["sha"]:
        if expected:
            raise ValueError("main has changed. Review a new candidate.")
        print("Skipping a superseded run")
        return
    if expected:
        reviews = api(f"actions/runs/{os.environ['GITHUB_RUN_ID']}/approvals")
        if not approved(reviews, int(os.environ["GITHUB_REPOSITORY_OWNER_ID"])):
            raise ValueError("Missing owner approval for release-tag")
    release = api("releases/latest")
    plan = due(release, head)
    if not plan:
        if expected:
            raise ValueError("The candidate is no longer eligible")
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as out:
            print(f"本次无需审批。上次正式版发布满 72 小时的时间为 {eligible_at(release['published_at'])}。", file=out)
        return
    tree = prepare(plan, head)
    subprocess.run([sys.executable, "Tools/source.py", "--check"], check=True)
    if expected:
        if tree != expected:
            raise ValueError("Candidate differs from the reviewed tree")
        commit = git("-c", "user.name=github-actions[bot]",
                     "-c", "user.email=41898282+github-actions[bot]@users.noreply.github.com",
                     "commit-tree", tree, "-p", head, "-m", f"chore: release CropTack {plan.version}").strip()
        with open(os.environ["GITHUB_OUTPUT"], "a") as output:
            print(f"commit={commit}", file=output)
    else:
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as out:
            print("### 批准后将发布以下版本\n", file=out)
            for line in summary(plan, head).splitlines():
                print("    " + line, file=out)
        with open(os.environ["GITHUB_OUTPUT"], "a") as output:
            print(f"tree={tree}\ntag={plan.tag}", file=output)


if __name__ == "__main__":
    try:
        run()
    except (ValueError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
