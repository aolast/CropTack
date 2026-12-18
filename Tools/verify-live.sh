#!/bin/bash
set -euo pipefail
[[ $GITHUB_REF_NAME =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]
file="CropTack-${GITHUB_REF_NAME#v}-arm64.dmg"
mkdir -p .build/live
for item in "$file" "$file.sha256" appcast.xml; do
    curl -fsSL --retry 3 --max-time 120 "https://github.com/aolast/CropTack/releases/latest/download/$item" -o ".build/live/$item"
done
(cd .build/live && shasum -a 256 -c "$file.sha256")
PYTHONPATH=Tools python3 - "$file" <<'PY'
import appcast, plistlib, sys
from pathlib import Path

live = Path(".build/live")
appcast.verify(plistlib.loads(Path("Info.plist").read_bytes()), (live / sys.argv[1]).read_bytes(),
               (live / "appcast.xml").read_bytes())
PY
node Tools/verify-site.cjs
