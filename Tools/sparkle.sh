#!/bin/bash
set -euo pipefail
version=2.11.0
dir=".build/sparkle-$version"
archive="$dir.tar.xz"
sha=34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e
mkdir -p "$dir"
if ! test -f "$archive"; then
    curl -fsSL --retry 3 "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-$version.tar.xz" -o "$archive.partial"
    mv "$archive.partial" "$archive"
fi
echo "$sha  $archive" | shasum -a 256 -c -
tar -xf "$archive" -C "$dir"
touch "$dir/.checked"
