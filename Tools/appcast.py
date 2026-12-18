"""Build and validate the single stable GitHub release consumed by Sparkle."""
import os
import re
import plistlib
from pathlib import Path
import subprocess
import sys
from xml.etree import ElementTree as ET


PUBLIC_KEY = "1xKOUjwgSvIMm+NO7E+5AK9FuOasPvfLo8Ck+WI1G4g="
RELEASES = "https://github.com/aolast/CropTack/releases/"
FEED = RELEASES + "latest/download/appcast.xml"
NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
PACKAGES = Path(".build/packages")
APP = Path(".build/distribution/CropTack.app/Contents")
ET.register_namespace("sparkle", NS)


def require(condition, reason):
    if not condition:
        raise SystemExit(reason)


def manifest(info, size, signature):
    version = info["CFBundleShortVersionString"]
    name = f"CropTack-{version}-arm64.dmg"
    root = ET.Element("rss", version="2.0")
    channel = ET.SubElement(root, "channel")
    ET.SubElement(channel, "title").text = info["CFBundleName"]
    ET.SubElement(channel, ET.QName(NS, "bundleIdentifier")).text = info["CFBundleIdentifier"]
    item = ET.SubElement(channel, "item")
    ET.SubElement(item, "title").text = version
    for key, value in [("version", info["CFBundleVersion"]), ("shortVersionString", version),
                       ("minimumSystemVersion", info["LSMinimumSystemVersion"])]:
        ET.SubElement(item, ET.QName(NS, key)).text = value
    ET.SubElement(item, "link").text = RELEASES + "tag/v" + version
    enclosure = ET.SubElement(item, "enclosure", url=RELEASES + f"download/v{version}/{name}",
                              length=str(size), type="application/octet-stream")
    enclosure.set(ET.QName(NS, "edSignature"), signature)
    ET.indent(root)
    return ET.tostring(root, encoding="utf-8", xml_declaration=True) + b"\n"


def verify_signature(payload, signature):
    # Node's built-in Ed25519 verifier needs only the public key, including in CI.
    verifier = """
    const crypto = require('node:crypto');
    const key = crypto.createPublicKey({
        key: Buffer.concat([Buffer.from('302a300506032b6570032100', 'hex'),
                            Buffer.from(process.argv[1], 'base64')]),
        format: 'der', type: 'spki'
    });
    if (!crypto.verify(null, require('node:fs').readFileSync(0), key,
                       Buffer.from(process.argv[2], 'base64'))) process.exit(1);
    """
    result = subprocess.run(["node", "-e", verifier, PUBLIC_KEY, signature], input=payload)
    require(result.returncode == 0, "Invalid Sparkle signature")


def verify(info, archive, feed):
    payload, _, footer = feed.partition(b"<!-- sparkle-signatures:\n")
    match = re.fullmatch(rb"edSignature: ([A-Za-z0-9+/]{86}==)\nlength: (\d+)\n-->\n", footer)
    require(match and int(match[2]) == len(payload), "Missing or malformed appcast signature")
    verify_signature(payload, match[1].decode())
    enclosure = ET.fromstring(payload).find("./channel/item/enclosure")
    require(enclosure is not None, "Missing update")
    signature = enclosure.get(f"{{{NS}}}edSignature", "")
    require(re.fullmatch(r"[A-Za-z0-9+/]{86}==", signature), "Missing archive signature")
    require(payload == manifest(info, len(archive), signature), "Unexpected update URL, version or size")
    verify_signature(archive, signature)
    print("Verified appcast.xml and DMG signatures")


def check(info):
    check_app(info)
    archive = PACKAGES / f"CropTack-{info['CFBundleShortVersionString']}-arm64.dmg"
    verify(info, archive.read_bytes(), (PACKAGES / "appcast.xml").read_bytes())


def check_app(info):
    packaged = plistlib.loads((APP / "Info.plist").read_bytes())
    for key in ("CFBundleIdentifier", "CFBundleVersion", "CFBundleShortVersionString", "LSMinimumSystemVersion"):
        require(packaged[key] == info[key], f"Release mismatch: {key}")
    require((APP / "Frameworks/Sparkle.framework/Sparkle").is_file(), "Missing Sparkle")
    require(packaged.get("SUFeedURL") == FEED and packaged.get("SUPublicEDKey") == PUBLIC_KEY,
            "This release must use the official GitHub feed and public key")
    for key in ("SUEnableAutomaticChecks", "SUVerifyUpdateBeforeExtraction", "SURequireSignedFeed",
                "SURequireFeedBundleIdentifier"):
        require(packaged.get(key) is True, f"Missing {key}")
    require(packaged.get("SUAllowsAutomaticUpdates") is False and packaged.get("SUAllowsPackageUpdates") is False,
            "Automatic installs and package updates must be disabled")


def sign(info, tools):
    check_app(info)
    account = info["CFBundleIdentifier"]
    # Keep the key off the command line, filesystem and child process environment.
    key = os.environ.pop("SPARKLE_PRIVATE_KEY", "").strip()
    if key:
        command = [tools / "sign_update", "--ed-key-file", "-"]
    else:
        require(not os.getenv("GITHUB_ACTIONS"), "Missing SPARKLE_PRIVATE_KEY")
        public = subprocess.check_output([tools / "generate_keys", "--account", account, "-p"], text=True).strip()
        require(public == PUBLIC_KEY, "Wrong Sparkle signing key")
        command = [tools / "sign_update", "--account", account]
    archive = PACKAGES / f"CropTack-{info['CFBundleShortVersionString']}-arm64.dmg"
    signature = subprocess.check_output(command + ["-p", archive], input=key, text=True).strip()
    feed = PACKAGES / "appcast.xml"
    feed.write_bytes(manifest(info, archive.stat().st_size, signature))
    subprocess.run(command + ["--disable-signing-warning", feed], input=key, text=True, check=True)
    check(info)


if __name__ == "__main__":
    if sys.argv[1:] == ["public-key"]:
        print(PUBLIC_KEY)
    elif sys.argv[1:] == ["check"]:
        check(plistlib.loads(Path("Info.plist").read_bytes()))
    elif len(sys.argv) == 3 and sys.argv[1] == "sign":
        sign(plistlib.loads(Path("Info.plist").read_bytes()), Path(sys.argv[2]))
    else:
        sys.exit("Usage: appcast.py public-key | check | sign <Sparkle bin directory>")
