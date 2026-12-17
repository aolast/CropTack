"""Publish exactly the signed build staged by the maintainer for this tag."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess

import appcast


def api(endpoint, *args):
    return subprocess.check_output(["gh", "api", endpoint, *args])


def verify(assets, name, fetch):
    expected = {name, name + ".sha256", "appcast.xml"}
    workers = ("CropTack-MLX", "CropTack-ONNX")
    expected.update(worker + ext for worker in workers for ext in (".json", ".snapocr"))
    if len(assets) != len(expected) or {a["name"] for a in assets} != expected:
        raise SystemExit("Expected DMG, signed appcast, checksum and both OCR components with manifests")
    data = {}
    for asset in assets:
        limit = 4096 if asset["name"].endswith((".json", ".sha256", ".xml")) else 256 * 1024 * 1024
        if asset["state"] != "uploaded" or not 0 < asset["size"] <= limit:
            raise SystemExit("Incomplete upload")
        content = fetch(asset["id"])
        if len(content) != asset["size"]:
            raise SystemExit("Incomplete download")
        data[asset["name"]] = content
    digest = hashlib.sha256(data[name]).hexdigest()
    if data[name + ".sha256"] != f"{digest}  {name}\n".encode():
        raise SystemExit("DMG checksum or filename mismatch")
    print(f"Verified {name}   {digest}")
    info = plistlib.loads(Path("Info.plist").read_bytes())
    appcast.verify(info, data[name], data["appcast.xml"])
    build = int(info["CFBundleVersion"])
    for worker in workers:
        archive = data[worker + ".snapocr"]
        manifest = json.loads(data[worker + ".json"])
        digest = hashlib.sha256(archive).hexdigest()
        if (manifest != dict(build=build, bytes=len(archive), sha256=digest)
                or type(manifest["build"]) is not int or type(manifest["bytes"]) is not int):
            raise SystemExit(f"Unexpected build, size or checksum for {worker}")
        print(f"Verified {worker}   {digest}")


def main():
    tag = os.environ["GITHUB_REF_NAME"]
    if not re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+", tag) or os.environ["GITHUB_REF"] != "refs/tags/" + tag:
        raise SystemExit("Expected a release tag")
    base = "repos/" + os.environ["GITHUB_REPOSITORY"] + "/releases"
    pages = json.loads(api(base, "--paginate", "--slurp"))
    drafts = [r for page in pages for r in page if r["tag_name"] == tag and r["draft"]]
    if len(drafts) != 1 or drafts[0]["target_commitish"] != os.environ["GITHUB_SHA"]:
        raise SystemExit("Stage a single draft for the exact tagged commit before publishing")
    draft = drafts[0]
    verify(draft["assets"], f"CropTack-{tag[1:]}-arm64.dmg",
           lambda i: api(f"{base}/assets/{i}", "-H", "Accept: application/octet-stream"))
    published = json.loads(api(f"{base}/{draft['id']}", "--method", "PATCH", "-F", "draft=false"))
    if published["draft"] or published["tag_name"] != tag:
        raise SystemExit("Unexpected publication response")
    print(published["html_url"])


if __name__ == "__main__":
    main()
