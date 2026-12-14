#!/bin/bash
set -euo pipefail
mkdir -p .build/sparkle
archive=.build/sparkle.tar.xz
sha=1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27
if ! test -f "$archive"; then
    curl -fsSL --retry 3 https://github.com/sparkle-project/Sparkle/releases/download/2.10.1/Sparkle-2.10.1.tar.xz -o "$archive.partial"
    mv "$archive.partial" "$archive"
fi
echo "$sha  $archive" | shasum -a 256 -c -
tar -xf "$archive" -C .build/sparkle
touch .build/sparkle/.checked
