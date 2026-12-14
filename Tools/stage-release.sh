#!/bin/bash
# Run on the signing Mac after make notarize, from a clean, pushed checkout.
set -euo pipefail
repo=aolast/CropTack
version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
tag=v$version
commit=$(git rev-parse HEAD)
if [[ -n $(git status --porcelain) || $(gh api "repos/$repo/commits/main" --jq '.sha') != "$commit" ]]; then
    echo "Push the clean release commit to $repo main first." >&2
    exit 1
fi
if [[ $(gh repo view "$repo" --json visibility --jq .visibility) != PRIVATE ]]; then
    echo "Review the release process before publishing outside the private repository." >&2
    exit 1
fi
GITHUB_REF="refs/tags/$tag" python3 Tools/source.py --check
file=CropTack-$version-arm64.dmg
cd .build/packages
python3 - "$file" <<'PY'
import hashlib
from pathlib import Path
import sys

name = sys.argv[1]
digest = hashlib.sha256(Path(name).read_bytes()).hexdigest()
if Path(name + ".sha256").read_bytes() != f"{digest}  {name}\n".encode():
    sys.exit("Invalid checksum")
PY
xcrun stapler validate "$file"
spctl --assess --type open --context context:primary-signature --verbose "$file"
notes=$(mktemp)
trap 'rm -f "$notes"' EXIT
{
    echo 'Apple Silicon · macOS 15.2+ · Developer ID · Apple notarized'
    echo
    echo "下载 **$file**，打开镜像并拖入「应用程序」。首次截图时按提示允许屏幕录制。"
    echo
    echo "Open **$file** and drag CropTack into Applications. Allow screen recording when prompted."
    echo
    echo "[功能演示 · Demos](https://github.com/$repo/tree/$tag#readme)"
    echo
    awk '/^## / { if (++n > 1) exit } n == 1' ../../CHANGELOG.md
    echo
    echo '### SHA-256'
    echo
    echo '~~~'
    cat "$file.sha256"
    echo '~~~'
} > "$notes"
gh release create "$tag" --repo "$repo" --draft --target "$commit" --title "CropTack $version" \
    --notes-file "$notes" "$file" "$file.sha256"
echo "Review the draft, then run git tag $tag $commit && git push origin refs/tags/$tag"
