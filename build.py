"""Render the two static pages from native macOS string tables."""
import html
import json
from pathlib import Path
import re
import subprocess

template = Path("template.html").read_text()
keys = set(re.findall(r"{{(\w+)}}", template))
for locale, page in [("en", "index"), ("zh-Hans", "zh")]:
    path = Path(f"Resources/{locale}.lproj/Localizable.strings")
    strings = json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", path]))
    names = re.findall(r'^"(\w+)"\s*=', path.read_text(), re.M)
    if sorted(names) != sorted(strings) or not all(strings.values()):
        raise SystemExit(f"{path}: duplicate or empty string")
    strings["locale"] = locale
    if keys != strings.keys():
        raise SystemExit(f"{path}: check keys {keys ^ strings.keys()}")
    output = re.sub(r"{{(\w+)}}", lambda m: html.escape(strings[m[1]]), template)
    Path(f"docs/{page}.html").write_text(output)
    print(f"{page}.html: {len(names)} strings")
