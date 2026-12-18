#!/bin/bash
set -euo pipefail
profile=${NOTARY_PROFILE:-}
if [[ -z "$profile" && -f .local/notary-profile ]]; then
    profile=$(<.local/notary-profile)
fi
profile=${profile:-CropTack-notary}
auth=(--keychain-profile "$profile")
if [[ -n ${NOTARY_KEYCHAIN:-} ]]; then auth+=(--keychain "$NOTARY_KEYCHAIN"); fi
if [[ ${1:-} == --check-profile ]]; then
    xcrun notarytool history "${auth[@]}" --output-format json >/dev/null
    echo "Notary authentication OK"
    exit 0
fi
if [[ ${1:-} == --ocr ]]; then
    cd .build/distribution/ocr
    xcrun notarytool submit workers.zip "${auth[@]}" --wait --output-format json > submission.json
    cat submission.json
    [[ $(plutil -extract status raw submission.json) == Accepted ]]
    shasum -a 256 CropTack-{MLX,ONNX}.{json,snapocr} > accepted.sha256
    exit 0
fi
app=$1
codesign --verify --strict --deep "$app"
codesign -dv --verbose=4 "$app" 2>&1 | grep '^Authority=Developer ID Application:'
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
dmg=".build/packages/CropTack-$version-DeveloperID.dmg"
mkdir -p .build/packages
zip=".build/packages/CropTack-$version-notary.zip"
ditto -c -k --keepParent "$app" "$zip"
xcrun notarytool submit "$zip" "${auth[@]}" --wait --output-format json > .build/packages/app-submission.json
cat .build/packages/app-submission.json
[[ $(plutil -extract status raw .build/packages/app-submission.json) == Accepted ]]
xcrun stapler staple "$app"
xcrun stapler validate "$app"
spctl --assess --type execute --verbose "$app"
bash Tools/package.sh "$app" DeveloperID
xcrun notarytool submit "$dmg" "${auth[@]}" --wait --output-format json > .build/packages/dmg-submission.json
cat .build/packages/dmg-submission.json
[[ $(plutil -extract status raw .build/packages/dmg-submission.json) == Accepted ]]
xcrun stapler staple "$dmg"
xcrun stapler validate "$dmg"
hdiutil verify -quiet "$dmg"
# Stapling changes the DMG. Hash only the final bytes for GitHub Releases.
(
    cd .build/packages
    asset="CropTack-$version-arm64.dmg"
    cp "$(basename "$dmg")" "$asset"
    shasum -a 256 "$asset" > "$asset.sha256"
    shasum -a 256 -c "$asset.sha256"
)
