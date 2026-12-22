#!/bin/bash
set -euo pipefail
app=$1
identity=${SIGN_IDENTITY:-}
opts=(--timestamp=none)
if [[ ${DISTRIBUTION:-0} = 1 ]]; then
    idType='Developer ID Application:'
    opts=(--timestamp --options runtime)
else
    idType='Apple Development:'
fi
if [[ "$identity" != - || ${DISTRIBUTION:-0} = 1 ]]; then
    ids=$(security find-identity -v -p codesigning | awk -v label="$idType" 'index($0, "\"" label) {print $2}')
fi
if [[ -z "$identity" ]]; then
    if [[ $(printf '%s\n' "$ids" | grep -c .) != 1 ]]; then
        echo "Select an installed $idType identity using SIGN_IDENTITY=<SHA1>. Use make local for a temporary build." >&2
        exit 1
    fi
    identity=$ids
fi
if [[ ${DISTRIBUTION:-0} = 1 ]] && ! grep -Fxq "$identity" <<< "$ids"; then
    echo "Distribution requires a Developer ID Application identity." >&2
    exit 1
fi
sign() { codesign --force --sign "$identity" "${opts[@]}" "$1"; }
frameworks="$app/Contents/Frameworks"
for lib in "$frameworks"/*.dylib; do
    if [[ -f "$lib" ]]; then sign "$lib"; fi
done
if [[ -d "$frameworks/Sparkle.framework" ]]; then
    sparkle="$frameworks/Sparkle.framework/Versions/B"
    for xpc in "$sparkle"/XPCServices/*.xpc; do
        codesign --force --sign "$identity" "${opts[@]}" --preserve-metadata=entitlements "$xpc"
    done
    sign "$sparkle/Autoupdate"
    sign "$sparkle/Updater.app"
    sign "$frameworks/Sparkle.framework"
fi
if [[ -d "$app/Contents/Helpers" ]]; then
    sign "$app/Contents/Helpers/CropTackProof"
    sign "$app/Contents/Helpers/CropTackClaude"
fi
codesign --force --sign "$identity" "${opts[@]}" --entitlements Tools/CropTack.entitlements "$app"
codesign --verify --deep --strict "$app"
codesign -d -r- "$app"
