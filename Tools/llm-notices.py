"""Collect notices for the pinned Swift packages used by the OCR helper."""
import json
from pathlib import Path
import sys

checkouts = {path.name.lower(): path for path in Path(".build/llm/checkouts").iterdir()}
notices = []
for pin in json.loads(Path("LLM/Package.resolved").read_text())["pins"]:
    root = checkouts[pin["identity"]]
    notices.append(f'{root.name} {pin["state"]["version"]}\n{pin["location"]}')
    directories = [root]
    if root.name == "aws-crt-swift":
        directories.extend(file.parent for file in sorted((root / "aws-common-runtime").glob("*/LICENSE")))
    for directory in directories:
        for name in ("LICENSE", "LICENSE.txt", "NOTICE", "NOTICE.txt", "THIRD-PARTY-LICENSES"):
            file = directory / name
            if file.is_file():
                notices.extend([str(file.relative_to(root.parent)), file.read_text().strip()])

Path(sys.argv[1]).write_text("\n\n".join(notices) + "\n")
