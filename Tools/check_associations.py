"""Enforce the same file association policy in source archives and built apps."""
from pathlib import Path
import plistlib
import sys


def check_associations(info):
    # Launch Services can choose even an Alternate editor as the default.
    if "CFBundleDocumentTypes" in info:
        raise SystemExit("Remove CFBundleDocumentTypes: CropTack must not register file associations")


if __name__ == "__main__":
    check_associations(plistlib.loads(Path(sys.argv[1]).read_bytes()))
