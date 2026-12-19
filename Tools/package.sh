#!/bin/bash
set -euo pipefail
app=$1
kind=$2
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
codesign --verify --deep --strict "$app"
if [[ "$(lipo -archs "$app/Contents/MacOS/CropTack")" != arm64 ]]; then
    echo "Expected an Apple Silicon (arm64 only) executable" >&2
    exit 1
fi
mkdir -p .build/packages
stage=$(mktemp -d .build/packages/pkg.XXXXXXXX)
trap 'rm -rf "$stage"' EXIT
product=$(plutil -extract CFBundleName raw "$app/Contents/Info.plist")
ditto "$app" "$stage/$product.app"
ln -s /Applications "$stage/Applications"
name=".build/packages/CropTack-$version-$kind.dmg"
hdiutil create -quiet -volname "$product" -fs HFS+ -srcfolder "$stage" -format UDZO -ov "$name"
if [[ "$kind" = "DeveloperID" ]]; then
    identity=${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/"Developer ID Application:/ {print $2}')}
    codesign --force --timestamp --sign "$identity" "$name"
    codesign --verify --strict "$name"
fi
hdiutil verify -quiet "$name"
echo "$name"
