"""Check and package a public source tree without requiring a Git checkout."""
import argparse
import gzip
import hashlib
import io
import os
from pathlib import Path
import plistlib
import re
import subprocess
import tarfile
import tempfile

from check_associations import check_associations


ROOT_FILES = """
.gitignore .swift-format AGENTS.md DESIGN.md DESIGN.en.md Design/guide.html Makefile Info.plist LICENSE README.md README.en.md
LLM/Package.swift LLM/Core/Package.swift LLM/Package.resolved
CHANGELOG.md CONTRIBUTING.md DEVELOPMENT.md GUIDE.md PERFORMANCE.md PRIVACY.md SECURITY.md
RELEASE.md ROADMAP.md THIRD_PARTY_NOTICES.md WINDOWS.md .github/workflows/release.yml
.githooks/commit-msg .github/workflows/commits.yml .github/workflows/candidate.yml
""".split()
DEMOS = {Path("Media") / (clip + suffix)
         for clip in ("01-capture", "02-edit", "03-zoom", "04-table", "05-scan", "06-scroll")
         for suffix in (".gif", ".mp4")}
PATTERNS = """
LLM/Sources/CropTackLLM/*.swift LLM/Sources/CropTackClaude/*.swift LLM/Sources/ClaudeProvider/*.swift
LLM/Core/Sources/ProofCore/*.swift LLM/Core/Sources/StandardProviders/*.swift LLM/Core/Sources/CropTackProof/*.swift
LLM/Tests/CropTackLLMTests/*.swift
Design/*.svg Native/*.mm Native/*.h Native/*.cpp Sources/*.swift Tests/*.swift
Tools/CropTack.entitlements Tools/*.sh Tools/*.py Tools/*.cjs Tools/*.swift Tools/BackendBench/*.py Tools/BackendBench/*.swift
Tools/BackendBench/*.cpp Tools/models.sha256 Tools/PaddleOCR-LICENSE.txt
Resources/*.lproj/Localizable.strings Resources/*.lproj/InfoPlist.strings
""".split()
# A small tripwire for common accidental inclusions. Never print matching text.
PRIVATE = re.compile(
    r"-----BEGIN (?:[A-Z0-9 ]*PRIVATE KEY|CERTIFICATE REQUEST)-----|"
    r"(?:github_pat_|gh[pousr]_)[A-Za-z0-9_]{30,}|"
    r"/[U]sers/[^/\s]+/|/[p]rivate/var/folders/|"
    r"(?:Apple Development|Developer ID Application): [^\n]+ \([A-Z0-9]{10}\)"
)


def check(condition, message):
    if not condition:
        raise SystemExit(message)


def sources():
    files = {Path(p) for p in ROOT_FILES} | DEMOS
    for pattern in PATTERNS:
        for path in Path(".").glob(pattern):
            if not any(part.startswith(".") for part in path.parts):
                files.add(path)
    if Path(".git").exists():
        tracked = subprocess.check_output(["git", "ls-files", "-z"]).decode().split("\0")
        extra = sorted({Path(p) for p in tracked if p} - files)
        check(not extra, f"Tracked paths outside the public file list: {extra}")
    data = {}
    for path in sorted(files):
        check(path.is_file() and path.resolve() == Path.cwd() / path, f"Missing or linked file: {path}")
        content = path.read_bytes()
        if path in DEMOS:
            valid = content.startswith(b"GIF89a") if path.suffix == ".gif" else content[4:8] == b"ftyp"
            check(valid and len(content) < 5 * 1024 * 1024, f"Unexpected demo format or size: {path}")
            data[path] = content
            continue
        check(b"\0" not in content and not PRIVATE.search(content.decode("utf-8")), f"Review before sharing: {path}")
        data[path] = content
    for path, content in data.items():
        if path.suffix != ".md":
            continue
        for link in re.findall(r"\]\(([^)]+)\)", content.decode()):
            if "://" in link:
                continue
            name, _, anchor = link.partition("#")
            target = path.parent / name if name else path
            check(target in data, f"{path}: unknown file {link}")
            if anchor:
                titles = re.findall(r"^#+ (.+)", data[target].decode(), re.M)
                check(any(re.sub(r"[^\w -]", "", t).lower().replace(" ", "-") == anchor for t in titles),
                      f"{path}: unknown heading {link}")
    return data


def archive(files, version):
    folder = Path(".build/packages")
    folder.mkdir(parents=True, exist_ok=True)
    prefix = "CropTack-" + version
    target = folder / (prefix + "-source.tar.gz")
    with tempfile.TemporaryDirectory(dir=folder) as directory:
        tmp = Path(directory) / target.name
        # Omit machine-specific owners, permissions, timestamps and extended attributes.
        with tmp.open("wb") as output, gzip.GzipFile(filename="", fileobj=output, mode="wb", mtime=0) as gz:
            with tarfile.open(fileobj=gz, mode="w", format=tarfile.USTAR_FORMAT) as tar:
                for path, content in files.items():
                    entry = tarfile.TarInfo(f"{prefix}/{path}")
                    entry.size = len(content)
                    entry.mode = 0o755 if path.suffix == ".sh" or path.parent == Path(".githooks") else 0o644
                    tar.addfile(entry, io.BytesIO(content))
        digest = hashlib.sha256(tmp.read_bytes()).hexdigest()
        checksum = tmp.with_name(tmp.name + ".sha256")
        checksum.write_text(f"{digest}  {target.name}\n")
        tmp.replace(target)
        checksum.replace(folder / checksum.name)
    print(target, digest)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    files = sources()
    info = plistlib.loads(files[Path("Info.plist")])
    check_associations(info)
    version = info["CFBundleShortVersionString"]
    build = info["CFBundleVersion"]
    check(re.fullmatch(r"\d+\.\d+\.\d+", version) and re.fullmatch("[1-9][0-9]*", build),
          "Expected a three-part version and a positive build number")
    tag = os.environ.get("GITHUB_REF", "")
    if tag.startswith("refs/tags/"):
        check(tag == "refs/tags/v" + version, "Tag and Info.plist version differ")
    first = re.search(r"^## (\d+\.\d+\.\d+)\b", files[Path("CHANGELOG.md")].decode(), re.M)
    check(first and first[1] == version, "Update the first version heading in CHANGELOG.md")
    print(f"CropTack {version} ({build}): checked {len(files)} source files")
    if not args.check:
        archive(files, version)


if __name__ == "__main__":
    main()
