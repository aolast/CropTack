"""Exercise the release gate using a disposable repository and a controlled clock."""
from datetime import datetime, timedelta, timezone
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import release_candidate as workflow
from release_candidate import due, metadata, prepare


PUBLISHED = datetime(2026, 1, 31, 8, 0, tzinfo=timezone.utc)
RELEASE = dict(tag_name="v0.5.0", published_at=PUBLISHED.isoformat())
READY = PUBLISHED + timedelta(hours=72)


def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.addCleanup(os.chdir, Path.cwd())
        os.chdir(folder.name)
        env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
        env.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1")
        clean = patch.dict(os.environ, env, clear=True)
        clean.start()
        self.addCleanup(clean.stop)
        git("init", "-q", "-b", "main")
        git("config", "user.name", "Fixture")
        git("config", "user.email", "fixture@example.invalid")
        info = dict(CFBundleShortVersionString="0.5.0", CFBundleVersion="46", Other="preserved")
        Path("Info.plist").write_bytes(plistlib.dumps(info))
        Path("CHANGELOG.md").write_text("# History\n\n## 0.5.0\n\n- Previous\n")
        git("add", ".")
        git("commit", "-qm", "chore: initial")
        git("tag", RELEASE["tag_name"])

    def commit(self, message):
        git("commit", "--allow-empty", "-qam", message)
        return git("rev-parse", "HEAD")

    def test_due_and_metadata(self):
        self.assertIsNone(due(RELEASE, "HEAD", READY))
        self.assertIsNone(due(RELEASE, self.commit("docs: instructions"), READY))
        fix = self.commit("fix: patch")
        self.assertIsNone(due(RELEASE, fix, READY - timedelta(seconds=1)))
        self.assertEqual(due(RELEASE, fix, READY).version, "0.5.1")
        head = self.commit("feat: record\n\nRelease-Note: 录制声音\nHomepage: update")
        plan = due(RELEASE, head, READY)
        self.assertEqual((plan.tag, plan.homepage), ("v0.6.0", "update"))
        files = metadata(plan, head)
        self.assertEqual(plistlib.loads(files["Info.plist"]),
                         dict(CFBundleShortVersionString="0.6.0", CFBundleVersion="47", Other="preserved"))
        self.assertEqual(files["CHANGELOG.md"].decode(),
                         "# History\n\n## 0.6.0\n\n- patch\n- 录制声音\n\n## 0.5.0\n\n- Previous\n")
        self.assertEqual(git("status", "--porcelain"), "")
        git("tag", plan.tag)
        with self.assertRaisesRegex(ValueError, "already exists"):
            due(RELEASE, head, READY)
        for name, content in files.items():
            Path(name).write_bytes(content)
        self.assertIsNone(due(RELEASE, self.commit("chore: release CropTack 0.6.0"), READY))

    def test_prepare(self):
        head = self.commit("fix: stabilize recording")
        plan = due(RELEASE, head, READY)
        with self.assertRaisesRegex(ValueError, "clean checkout"):
            prepare(plan, git("rev-parse", "HEAD^"))
        Path("CHANGELOG.md").write_text("pending local edits")
        with self.assertRaisesRegex(ValueError, "clean checkout"):
            prepare(plan, head)
        self.assertEqual(Path("CHANGELOG.md").read_text(), "pending local edits")
        git("restore", "CHANGELOG.md")
        tree = prepare(plan, head)
        self.assertEqual(git("diff", "--cached", "--name-only"), "CHANGELOG.md\nInfo.plist")
        self.assertEqual(git("rev-parse", "HEAD"), head)
        self.assertIn("## 0.5.1", git("show", tree + ":CHANGELOG.md"))

    def test_approval_and_push(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        tmp = Path(folder.name)
        remote = str(tmp / "remote.git")
        git("init", "-q", "--bare", remote)
        Path("Tools").mkdir()
        Path("Tools/source.py").write_text("assert __import__('sys').argv[1:] == ['--check']")
        git("add", "Tools/source.py")
        head = self.commit("fix: initial patch")
        git("push", "-q", remote, "main")
        output = tmp / "output"
        os.environ.update(GITHUB_REPOSITORY_ID="1495987929", GITHUB_SHA=head,
                          GITHUB_REF="refs/heads/main", GITHUB_EVENT_NAME="schedule",
                          GITHUB_REPOSITORY_OWNER_ID="123", GITHUB_RUN_ID="456",
                          GITHUB_OUTPUT=str(output), GITHUB_STEP_SUMMARY=str(tmp / "summary"))
        os.environ.pop("REVIEWED_TREE", None)
        responses = {"releases/latest": RELEASE, "commits/main": {"sha": head},
                     "actions/runs/456/approvals": []}
        with patch.object(workflow, "api", responses.__getitem__), patch.object(
                workflow, "due", lambda r, h: due(r, h, READY)):
            workflow.run()
            values = dict(line.split("=") for line in output.read_text().splitlines())
            self.assertEqual(values["tag"], "v0.5.1")
            self.assertIn("initial patch", (tmp / "summary").read_text())
            git("restore", "--staged", "--worktree", "Info.plist", "CHANGELOG.md")
            os.environ["REVIEWED_TREE"] = values["tree"]
            with self.assertRaisesRegex(ValueError, "owner approval"):
                workflow.run()
            review = dict(state="approved", user={"id": 123}, environments=[{"name": "release-tag"}])
            self.assertFalse(workflow.approved([review], 999))
            self.assertFalse(workflow.approved([dict(review, state="rejected")], 123))
            self.assertFalse(workflow.approved([dict(review, environments=[{"name": "release"}])], 123))
            responses["actions/runs/456/approvals"].append(review)
            responses["commits/main"]["sha"] = "another commit"
            with self.assertRaisesRegex(ValueError, "main has changed"):
                workflow.run()
            responses["commits/main"]["sha"] = head
            with patch.dict(os.environ, REVIEWED_TREE="wrong"):
                with self.assertRaisesRegex(ValueError, "reviewed tree"):
                    workflow.run()
            git("restore", "--staged", "--worktree", "Info.plist", "CHANGELOG.md")
            workflow.run()
        commit = dict(line.split("=") for line in output.read_text().splitlines())["commit"]
        self.assertEqual(git("show", "-s", "--format=%P %T", commit), head + " " + values["tree"])
        git("push", "--atomic", "-q", remote, commit + ":refs/heads/main", commit + ":refs/tags/v0.5.1")
        refs = git("ls-remote", remote, "refs/heads/main", "refs/tags/v0.5.1").splitlines()
        self.assertEqual([line.split()[0] for line in refs], [commit, commit])
        rival = self.commit("fix: competing push")
        result = subprocess.run(["git", "push", "--atomic", remote, rival + ":refs/heads/main",
                                 rival + ":refs/tags/v0.5.2"], capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(git("ls-remote", remote, "refs/tags/v0.5.2"), "")

    def test_inconsistent_metadata(self):
        Path("CHANGELOG.md").write_text("## 0.4.0\n")
        head = self.commit("perf: faster")
        with self.assertRaisesRegex(ValueError, "changelog"):
            metadata(due(RELEASE, head, READY), head)
        info = plistlib.loads(Path("Info.plist").read_bytes())
        info["CFBundleVersion"] = "48"
        Path("Info.plist").write_bytes(plistlib.dumps(info))
        head = self.commit("build: manual build")
        with self.assertRaisesRegex(ValueError, "build"):
            metadata(due(RELEASE, head, READY), head)


if __name__ == "__main__":
    unittest.main()
