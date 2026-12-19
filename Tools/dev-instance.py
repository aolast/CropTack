"""Print the stable development instance number and the current display version."""
import argparse
import fcntl
import plistlib
import re
import secrets
import subprocess
from pathlib import Path


def instance_number(adhoc):
    local = Path(".local")
    local.mkdir(mode=0o700, exist_ok=True)
    # A temporary signature must never replace a development certificate's identity.
    signed = local / "instance-id"
    temporary = local / "adhoc-instance-id"
    path, other = (temporary, signed) if adhoc else (signed, temporary)
    with (local / "instance.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if not path.exists():
            reserved = other.read_text().strip() if other.exists() else None
            number = str(100000 + secrets.randbelow(900000))
            while number == reserved:
                number = str(100000 + secrets.randbelow(900000))
            with path.open("x") as output:
                print(number, file=output)
        number = path.read_text().strip()
        if not re.fullmatch("[0-9]{6}", number):
            raise SystemExit(f"Invalid instance number in {path}. Expected six digits.")
        if other.exists() and other.read_text().strip() == number:
            raise SystemExit(f"Conflicting instance numbers in {signed} and {temporary}.")
        return number


def revision():
    # Source archives may have been unpacked inside an unrelated checkout.
    if not Path(".git").exists():
        return "source"
    head = subprocess.run(["git", "rev-parse", "--verify", "--quiet", "--short=7", "HEAD"],
                          capture_output=True, text=True)
    if head.returncode not in (0, 1):
        raise SystemExit(head.stderr)
    commit = head.stdout.strip() or "unborn"
    dirty = subprocess.check_output(["git", "status", "--porcelain", "--untracked-files=normal"])
    return commit + ("-dirty" if dirty else "")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--adhoc", action="store_true")
    options = parser.parse_args()
    version = plistlib.loads(Path("Info.plist").read_bytes())["CFBundleShortVersionString"]
    print(instance_number(options.adhoc), f"{version}-dev+{revision()}")
