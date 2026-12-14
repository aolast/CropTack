"""Publish exactly the signed build staged by the maintainer for this tag."""
import hashlib
import json
import os
import re
import subprocess


def api(endpoint, *args):
    return subprocess.check_output(["gh", "api", endpoint, *args])


def verify(assets, name, fetch):
    expected = {name, name + ".sha256"}
    if len(assets) != 2 or {a["name"] for a in assets} != expected:
        raise SystemExit("Expected only the arm64 DMG and its SHA-256 file")
    data = {}
    for asset in assets:
        if asset["state"] != "uploaded" or not asset["size"]:
            raise SystemExit("Incomplete upload")
        content = fetch(asset["id"])
        if len(content) != asset["size"]:
            raise SystemExit("Incomplete download")
        data[asset["name"]] = content
    digest = hashlib.sha256(data[name]).hexdigest()
    if data[name + ".sha256"] != f"{digest}  {name}\n".encode():
        raise SystemExit("DMG checksum or filename mismatch")
    print(f"Verified {name}   {digest}")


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
