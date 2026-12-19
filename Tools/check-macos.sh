#!/bin/bash
# A new SwiftPM dependency can raise a worker's deployment target independently of the app.
set -euo pipefail
minimum=$(plutil -extract LSMinimumSystemVersion raw Info.plist)
for binary in "$@"; do
    expected=$minimum
    if [[ ${binary##*/} == CropTackClaude ]]; then expected=27.0; fi
    actual=$(xcrun vtool -arch arm64 -show-build "$binary" | awk '$1 == "minos" {print $2}')
    if [[ "$actual" != "$expected" ]]; then
        echo "$binary targets macOS $actual, expected $expected" >&2
        exit 1
    fi
    links=$(xcrun otool -arch arm64 -L "$binary")
    if [[ ${binary##*/} != CropTackClaude && "$links" == *FoundationModels.framework/* ]]; then
        echo "Unexpected Foundation Models link in $binary" >&2
        exit 1
    fi
done
