"""Verify development metadata in disposable worktrees without signing or launching."""
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

from check_associations import check_associations

script = Path("Tools/dev-instance.py").resolve()
env = {key: value for key, value in os.environ.items() if not key.startswith(("GIT_", "MAKE")) and key != "MFLAGS"}


def identity(root, *args):
    return subprocess.check_output([sys.executable, script, *args], cwd=root, env=env, text=True).split()


def git(*args):
    return subprocess.check_output(["git", "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                                    "-c", "commit.gpgSign=false", "-c", "core.hooksPath=/dev/null",
                                    *args], cwd=root, env=env, text=True).strip()


# Inspect the actual Makefile settings without compiling or using certificates.
def settings(root, *flags):
    probe = 'include Makefile\nprobe:\n\t@echo "$(APP_BUNDLE_ID)|$(APP_NAME)|$(word 2,$(DEV_INFO))"\n'
    output = subprocess.check_output(["make", "-s", "-f", "-", "probe", "MAKECMDGOALS=build",
                                      "APP_BUNDLE_ID=ignored", "ED_PUBLIC_KEY=unused", *flags],
                                     cwd=root, env=env, input=probe, text=True)
    return output.strip().split("|")


with tempfile.TemporaryDirectory() as temp:
    root = Path(temp) / "source"
    root.mkdir()
    for name in ("Info.plist", ".gitignore", "Makefile"):
        shutil.copy(name, root)
    (root / "Tools").mkdir()
    shutil.copy(script, root / "Tools")
    info = plistlib.loads((root / "Info.plist").read_bytes())
    check_associations(info)
    public = info["CFBundleIdentifier"]
    # Cover both UTI-based and legacy extension registrations.
    for declaration in (
        {"CFBundleTypeRole": "Editor", "LSHandlerRank": "Alternate",
         "LSItemContentTypes": ["public.mpeg-4", "com.apple.quicktime-movie"]},
        {"CFBundleTypeRole": "Viewer", "CFBundleTypeExtensions": ["png"]},
    ):
        try:
            check_associations(dict(info, CFBundleDocumentTypes=[declaration]))
        except SystemExit as error:
            assert "CFBundleDocumentTypes" in str(error)
        else:
            raise AssertionError("File association passed the build check")
    assert settings(root, "DISTRIBUTION=1") == [public, "CropTack", ""]
    assert not (root / ".local").exists()
    number, version = identity(root)
    assert re.fullmatch("[1-9][0-9]{5}", number) and version.endswith("-dev+source")
    other, _ = identity(root, "--adhoc")
    assert number != other and identity(root, "--adhoc")[0] == other
    assert settings(root, "DISTRIBUTION=0", "SIGN_IDENTITY=") == [f"{public}.Dev.{number}", f"CropTack Dev {number}", version]
    assert settings(root, "DISTRIBUTION=0", "SIGN_IDENTITY=-") == [f"{public}.Dev.{other}", f"CropTack Dev {other}", version]

    git("init", "-q")
    git("add", ".")
    git("commit", "-qm", "Initial")
    first = git("rev-parse", "--short=7", "HEAD")
    assert identity(root) == [number, version.removesuffix("source") + first]
    linked = Path(temp) / "linked"
    git("worktree", "add", "-q", "--detach", str(linked))
    assert not (linked / ".local").exists()
    assert identity(linked)[1] == identity(root)[1]
    assert (linked / ".local/instance-id").is_file()
    (root / "change").write_text("new")
    assert identity(root)[1].endswith(first + "-dirty")
    git("add", "change")
    assert identity(root)[1].endswith(first + "-dirty")
    git("commit", "-qm", "Next")
    assert identity(root) == [number, version.removesuffix("source") + git("rev-parse", "--short=7", "HEAD")]
    assert identity(linked)[1].endswith(first)
    (root / ".local/instance-id").write_text("invalid")
    result = subprocess.run([sys.executable, script], cwd=root, env=env, capture_output=True)
    assert result.returncode and not result.stdout
print("Development identity, worktrees, source archives and revision labels PASS")
