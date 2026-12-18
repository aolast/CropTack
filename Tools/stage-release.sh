#!/bin/bash
# Run on the signing Mac after make notarize, from a clean, pushed checkout.
set -euo pipefail
export GH_HOST=github.com
repo=aolast/CropTack
if [[ $(gh api "repos/$repo" --jq '.id') != 1495987929 ]]; then
    echo "Unexpected release repository. Check the GitHub destination." >&2
    exit 1
fi
version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
tag=v$version
commit=$(git rev-parse HEAD)
if [[ -n $(git status --porcelain) || $(gh api "repos/$repo/commits/main" --jq '.sha') != "$commit" ]]; then
    echo "Push the clean release commit to $repo main first." >&2
    exit 1
fi
GITHUB_REF="refs/tags/$tag" python3 Tools/source.py --check
file=CropTack-$version-arm64.dmg
app=.build/distribution/CropTack.app
if [[ $(plutil -extract CropTackOCRBaseURL raw "$app/Contents/Info.plist") != "https://github.com/$repo/releases/download/$tag/" ]]; then
    echo "Rebuild with the matching GitHub OCR download URL." >&2
    exit 1
fi
(
    cd .build/distribution/ocr
    [[ $(plutil -extract status raw submission.json) == Accepted ]]
    shasum -a 256 CropTack-{MLX,ONNX}.{json,snapocr} | cmp - accepted.sha256
)
python3 Tools/appcast.py check
minimum=$(plutil -extract LSMinimumSystemVersion raw "$app/Contents/Info.plist")
cd .build/packages
ocr=(../distribution/ocr/CropTack-{MLX,ONNX}.{json,snapocr})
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
    echo "Apple Silicon · macOS $minimum+ · Developer ID · Apple notarized"
    echo
    echo "下载 **$file**，打开镜像并拖入「应用程序」。首次截图时按提示允许屏幕录制。"
    echo
    echo "Open **$file** and drag CropTack into Applications. Allow screen recording when prompted."
    echo
    echo '从 0.3.0 及更早版本升级，请先手动安装一次。此后可在应用内检查更新。'
    echo
    echo 'On 0.3.0 or earlier, install this release manually once to enable in-app updates.'
    echo
    echo '可选 OCR 引擎请在「文字识别引擎」菜单中选择并确认下载。CropTack 会自动安装，无需另行下载附件。'
    echo
    echo 'To add an OCR engine, choose it from the Text Recognition Engine menu and confirm the download. CropTack installs it automatically.'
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
if [[ ${1:-} == --prepare ]]; then
    mkdir ../release
    cp "$file" "$file.sha256" appcast.xml "${ocr[@]}" ../release/
    cp "$notes" ../release/notes.md
    exit 0
fi
gh release create "$tag" --repo "$repo" --draft --target "$commit" --title "CropTack $version" \
    --notes-file "$notes" "$file" "$file.sha256" appcast.xml "${ocr[@]}"
echo "Review the draft, then run git tag $tag $commit && git push origin refs/tags/$tag"
