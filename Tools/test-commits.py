"""Exercise the actual commit-msg hook, CI range check and read-only planner."""
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest

from commits import candidate, parse


class CommitTests(unittest.TestCase):
    def test_messages(self):
        for message in ["", "fix: ", "feat(ocr): add", "foo: nope", "fix:missing space",
                        "fix: subject\nbody", "feat: x\n\nRelease-Note: ",
                        "fix: x\n\nHomepage: yes", "feat: x\n\nHomepage: update\nHomepage: none",
                        "ci: x\n\nBREAKING CHANGE:"]:
            with self.subTest(message=message), self.assertRaises(ValueError):
                parse(message)
        change = parse("feat: record audio\n\nBody\n\nRelease-Note: 可录制系统声音。\nHomepage: update")
        self.assertEqual((change.description, change.homepage), ("可录制系统声音。", "update"))
        for marker in ("BREAKING CHANGE", "BREAKING-CHANGE"):
            self.assertTrue(parse(f"refactor: x\n\n{marker}: incompatible").breaking)

    def test_version(self):
        previous = (0, 5, 2)
        commits = [parse(f"{kind}: x") for kind in "chore test ci docs refactor build style".split()]
        self.assertIsNone(candidate(previous, commits))
        commits.extend([parse("perf: faster"), parse("fix: bug")])
        self.assertEqual(candidate(previous, commits), (0, 5, 3))
        commits.extend([parse("feat: x"), parse("feat: y")])
        self.assertEqual(candidate(previous, commits), (0, 6, 0))
        breaking = [parse("build!: raise minimum macOS version")]
        self.assertEqual(candidate(previous, breaking), (0, 6, 0))
        self.assertEqual(candidate((1, 5, 2), commits + breaking), (2, 0, 0))

    def test_git(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name in ("Makefile", ".githooks/commit-msg", "Tools/commits.py"):
                (root / name).parent.mkdir(exist_ok=True)
                shutil.copy(name, root / name)
            (root / "Info.plist").write_bytes(plistlib.dumps(
                {"CFBundleShortVersionString": "0.5.0", "CFBundleVersion": "46"}))
            env = {k: v for k, v in os.environ.items() if not k.startswith(("GIT_", "MAKE", "MFLAGS"))}
            env.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1")

            def run(*args, success=True):
                p = subprocess.run(args, cwd=root, env=env, text=True, capture_output=True)
                self.assertEqual(p.returncode == 0, success, (args, p.stdout, p.stderr))
                return p.stdout if success else p.stderr

            run("git", "init", "-q")
            run("git", "config", "user.name", "Fixture")
            run("git", "config", "user.email", "fixture@example.invalid")
            run("git", "config", "core.hooksPath", "custom")
            run("make", "install-hooks", success=False)
            self.assertEqual(run("git", "config", "core.hooksPath").strip(), "custom")
            run("git", "config", "--unset", "core.hooksPath")
            run("make", "install-hooks")
            run("make", "install-hooks")
            run("git", "add", "Info.plist")
            run("git", "commit", "-qm", "chore: initial")
            run("git", "tag", "v0.5.0")
            tool = [sys.executable, "Tools/commits.py"]
            self.assertIn("No release needed", run(*tool, "plan"))
            commit = ["git", "commit", "-q", "--allow-empty"]
            for subject in ("Add toolbar", "feat(pin): toolbar", "fix:  "):
                self.assertIn("without a scope", run(*commit, "-m", subject, success=False))
            run(*commit, "-m", "fix: 修复选区")
            run(*commit, "-m", "feat: record", "-m", "Release-Note: 支持录屏\nHomepage: update")
            self.assertIn("Checked 2 commits", run(*tool, "range", "v0.5.0"))
            preview = run(*tool, "plan", "--base", "v0.5.0", "--published-at", "2020-01-01T00:00:00Z")
            for expected in ("elapsed", "build 47", "## 0.6.0", "- 支持录屏", "Update bilingual"):
                self.assertIn(expected, preview)
            self.assertIn("wait until", run(*tool, "plan", "--published-at", "2099-01-01T00:00:00Z"))
            run("git", "diff", "--exit-code", "v0.5.0")
            run(*commit, "-m", "revert: undo recording")
            self.assertIn("Review reverted", run(*tool, "plan", success=False))
            run(*commit, "--no-verify", "-m", "oops")
            for cmd in (["range", "v0.5.0"], ["plan"]):
                self.assertIn("without a scope", run(*tool, *cmd, success=False))


if __name__ == "__main__":
    unittest.main()
