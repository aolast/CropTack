"""Validate a candidate against main and the latest release, then stage only verified files."""
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys

from publish import api, verify

REPO = "aolast/CropTack"
BASE = "repos/" + REPO
OUTPUT = Path(".build/release")


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def preflight():
    require(os.environ["GITHUB_REPOSITORY"] == REPO and os.environ["GITHUB_REPOSITORY_ID"] == "1495987929",
            "Wrong release repository")
    sha = os.environ["GITHUB_SHA"]
    require(sha == json.loads(api(BASE + "/commits/main"))["sha"] ==
            subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip(),
            "Release must match the current main commit")
    info = plistlib.loads(Path("Info.plist").read_bytes())
    version = info["CFBundleShortVersionString"]
    tag = "v" + version
    require(re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+", tag), "Invalid version")
    event, ref = os.environ["GITHUB_EVENT_NAME"], os.environ["GITHUB_REF"]
    require((event == "workflow_dispatch" and ref == "refs/heads/main") or
            (event == "push" and ref == "refs/tags/" + tag), "Invalid release event or version")
    last = json.loads(api(BASE + "/releases/latest"))["tag_name"]
    require(re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+", last), "Invalid previous version")

    def parts(value):
        return tuple(map(int, value[1:].split(".")))

    require(parts(tag) > parts(last), "Increment CFBundleShortVersionString before signing")
    previous = plistlib.loads(api(BASE + "/contents/Info.plist?ref=" + last,
                                  "-H", "Accept: application/vnd.github.raw+json"))
    require(int(info["CFBundleVersion"]) > int(previous["CFBundleVersion"]), "Increment CFBundleVersion")
    print("Release checks passed", last, "->", tag)
    return tag, sha


def check_files(tag):
    files = [p for p in OUTPUT.iterdir() if p.name != "notes.md"]
    require(all(p.is_file() and not p.is_symlink() for p in files), "Invalid file type")
    assets = [dict(name=p.name, id=p.name, size=p.stat().st_size, state="uploaded") for p in files]
    verify(assets, f"CropTack-{tag[1:]}-arm64.dmg", lambda name: (OUTPUT / name).read_bytes())
    notes = OUTPUT / "notes.md"
    require(notes.is_file(), "Missing release notes")
    minimum = plistlib.loads(Path("Info.plist").read_bytes())["LSMinimumSystemVersion"]
    require(notes.read_text().startswith(f"Apple Silicon · macOS {minimum}+ · "),
            "Release notes do not match the minimum macOS version")
    return files


def stage(tag, sha):
    require(os.environ["GITHUB_EVENT_NAME"] == "push", "Manual checks never publish")
    files = check_files(tag)
    pages = json.loads(api(BASE + "/releases", "--paginate", "--slurp"))
    matches = [r for page in pages for r in page if r["tag_name"] == tag]
    if not matches:
        subprocess.run(["gh", "release", "create", tag, "--repo", REPO, "--verify-tag",
                        "--draft", "--target", sha, "--title", "CropTack " + tag[1:],
                        "--notes-file", OUTPUT / "notes.md"], check=True)
        existing = {}
    else:
        require(len(matches) == 1 and matches[0]["draft"] and matches[0]["target_commitish"] == sha,
                "Refusing to change an existing release")
        existing = {a["name"]: a["id"] for a in matches[0]["assets"]}
    # Retrying an interrupted upload may fill gaps but cannot replace attachments.
    for name, asset_id in existing.items():
        require(name in {p.name for p in files} and
                api(f"{BASE}/releases/assets/{asset_id}", "-H", "Accept: application/octet-stream")
                == (OUTPUT / name).read_bytes(), "Draft does not match this build")
    missing = [p for p in files if p.name not in existing]
    if missing:
        subprocess.run(["gh", "release", "upload", tag, "--repo", REPO, *missing], check=True)


def check_draft(tag, sha):
    if os.environ["GITHUB_EVENT_NAME"] != "push":
        return
    pages = json.loads(api(BASE + "/releases", "--paginate", "--slurp"))
    matches = [r for page in pages for r in page if r["tag_name"] == tag]
    if not matches:
        return
    require(len(matches) == 1 and matches[0]["draft"] and matches[0]["target_commitish"] == sha,
            "Wrong draft or release already published")
    verify(matches[0]["assets"], f"CropTack-{tag[1:]}-arm64.dmg",
           lambda i: api(f"{BASE}/releases/assets/{i}", "-H", "Accept: application/octet-stream"))
    with open(os.environ["GITHUB_OUTPUT"], "a") as output:
        print("draft=true", file=output)


if __name__ == "__main__":
    if sys.argv[1:] == ["preflight"]:
        check_draft(*preflight())
    elif sys.argv[1:] == ["check-commit"]:
        preflight()
    elif sys.argv[1:] == ["stage"]:
        stage(*preflight())
    elif sys.argv[1:] == ["verify"]:
        check_files("v" + plistlib.loads(Path("Info.plist").read_bytes())["CFBundleShortVersionString"])
    else:
        sys.exit("Expected preflight, check-commit, verify or stage")
