#!/bin/bash
# Prepare a patch on a read-only runner. Never run site scripts with a write token.
set -euo pipefail
version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
mkdir -p .build/pages
git clone -q --single-branch -b codex/pages https://github.com/aolast/CropTack.git .build/site
cd .build/site
base=$(git rev-parse HEAD)
candidate="refs/heads/codex/pages-$version"
remote=$(git ls-remote --heads origin "$candidate")
if [[ -n "$remote" ]]; then
    git fetch --no-tags origin "$candidate"
    git merge --ff-only FETCH_HEAD
fi
python3 - "$version" <<'PY'
from pathlib import Path
import re
import sys

v = sys.argv[1]
path = Path("template.html")
pattern = r'(id="download"[^>]*href="https://github.com/aolast/CropTack/releases/download/)v[0-9.]+/CropTack-[0-9.]+-arm64.dmg"'
updated, count = re.subn(pattern, lambda m: m[1] + f'v{v}/CropTack-{v}-arm64.dmg"', path.read_text())
if count != 1:
    sys.exit("Expected one versioned DMG link")
path.write_text(updated)
PY
python3 build.py
git add template.html docs/index.html docs/zh.html
git diff --cached --check "$base"
git diff --cached --binary "$base" > ../pages/site.patch
printf '%s\n' "$base" > ../pages/base
