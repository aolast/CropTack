"""Validate CropTack commit messages and preview a release without changing the tree."""
import argparse
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from pathlib import Path
import plistlib
import re
import subprocess
import sys


TYPES = "feat fix perf refactor docs test ci build chore style revert".split()
TAG = r"v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)"
INTERVAL = timedelta(hours=72)


@dataclass(frozen=True)
class Change:
    kind: str
    description: str
    breaking: bool = False
    homepage: str = "review"


def parse(message):
    lines = message.strip("\r\n").splitlines()
    match = re.fullmatch(r"([a-z]+)(!)?: (\S.*)", lines[0] if lines else "")
    if not match or match[1] not in TYPES:
        raise ValueError("Use 'type: description' or 'type!: description' without a scope. "
                         "Example: fix: 修复截图偏移\nTypes: " + ", ".join(TYPES))
    kind, bang, description = match.groups()
    if len(lines) > 1 and lines[1].strip():
        raise ValueError("Leave a blank line after the subject")
    fields = {}
    for line in lines[2:]:
        field = re.match(r"^(BREAKING[ -]CHANGE|Release-Note|Homepage):", line)
        if not field:
            continue
        key = field[1].replace("BREAKING-CHANGE", "BREAKING CHANGE")
        value = line[field.end():].strip()
        if key in fields or not value or line[field.end()] != " ":
            raise ValueError(f"Expected one non-empty '{key}: value' line")
        fields[key] = value
    if "Homepage" in fields and fields["Homepage"] not in ("none", "update"):
        raise ValueError("Use 'Homepage: none' or 'Homepage: update'")
    return Change(kind, fields.get("Release-Note", description.strip()),
                  bool(bang or "BREAKING CHANGE" in fields), fields.get("Homepage", "review"))


def git(*args):
    return subprocess.check_output(["git", *args], text=True)


def changes(base, head, planning=False):
    history = git("log", "--reverse", "-z", "--format=%H%x00%B", f"{base}..{head}", "--")
    records = iter(history.split("\0"))
    result, errors = [], []
    for sha, message in zip(records, records):
        # One unpublished feature predates the hook. Never exempt new messages from validation.
        if planning and sha == "6fd9b62633ad2857c1f06f0113b712b0cf7b243e":
            result.append(Change("feat", "录屏支持悬浮控制、系统声音和麦克风，并可过滤 CropTack 窗口。",
                                 homepage="update"))
            continue
        try:
            result.append(parse(message))
        except ValueError as error:
            errors.append(f"{sha[:10]}: {error}")
    if errors:
        raise ValueError("\n".join(errors))
    return result


def candidate(version, commits):
    major, minor, patch = version
    if any(c.breaking for c in commits) and major:
        return major + 1, 0, 0
    if any(c.breaking or c.kind == "feat" for c in commits):
        return major, minor + 1, 0
    if any(c.kind in ("fix", "perf") for c in commits):
        return major, minor, patch + 1
    return None


@dataclass(frozen=True)
class ReleasePlan:
    previous: str
    version: str
    build: int
    notes: str
    breaking: bool
    homepage: str

    @property
    def tag(self):
        return "v" + self.version


def eligible_at(published_at):
    released = datetime.fromisoformat(published_at.replace("Z", "+00:00"))
    if released.tzinfo is None:
        raise ValueError("Release time must include a timezone")
    return released + INTERVAL


def release_plan(tag, head="HEAD"):
    if not tag:
        tag = git("describe", "--first-parent", "--tags", "--abbrev=0", "--match", "v[0-9]*").strip()
    match = re.fullmatch(TAG, tag)
    if not match:
        raise ValueError("Expected a release tag vX.Y.Z")
    base = "refs/tags/" + tag
    subprocess.run(["git", "merge-base", "--is-ancestor", base, head], check=True)
    info = plistlib.loads(git("show", f"{base}:Info.plist").encode())
    if info["CFBundleShortVersionString"] != tag[1:]:
        raise ValueError("Tag and released Info.plist disagree")
    commits = changes(base, head, planning=True)
    print(f"{tag} .. {git('rev-parse', '--short', head).strip()} ({len(commits)} commits)")
    if any(c.kind == "revert" for c in commits):
        raise ValueError("Review reverted changes before deciding the version")
    version = candidate(tuple(map(int, match.groups())), commits)
    if not version:
        print("No release needed")
        return
    visible = [c for c in commits if c.breaking or c.kind in ("feat", "fix", "perf")]
    homepage = "review" if any(c.homepage == "review" for c in visible) else "none"
    if any(c.homepage == "update" for c in commits):
        homepage = "update"
    number = ".".join(map(str, version))
    notes = f"## {number}\n\n" + "".join(f"- {c.description}\n" for c in visible)
    return ReleasePlan(tag, number, int(info["CFBundleVersion"]) + 1, notes,
                       any(c.breaking for c in commits), homepage)


def plan(tag, published_at):
    result = release_plan(tag)
    if not result:
        return
    if published_at:
        eligible = eligible_at(published_at)
        print("72h interval:", "elapsed" if datetime.now(timezone.utc) >= eligible else f"wait until {eligible}")
    print(f"Proposed build {result.build} (manual approval required)")
    if result.breaking:
        print("Review breaking changes and migration instructions")
    if result.homepage == "update":
        print("Update bilingual homepage and demos")
    elif result.homepage == "review":
        print("Review homepage impact")
    print("\n" + result.notes, end="")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("check").add_argument("file", type=Path)
    history = commands.add_parser("range")
    history.add_argument("base")
    history.add_argument("head", nargs="?", default="HEAD")
    preview = commands.add_parser("plan")
    preview.add_argument("--base")
    preview.add_argument("--published-at")
    args = parser.parse_args()
    if args.command == "check":
        parse(args.file.read_text(encoding="utf-8"))
    elif args.command == "range":
        print(f"Checked {len(changes(args.base, args.head))} commits")
    else:
        plan(args.base, args.published_at)


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
