"""Build two independent, signed OCR workers. No upload or key creation."""
import argparse
from contextlib import nullcontext
import gzip
import hashlib
import json
import os
import plistlib
import shutil
import struct
import subprocess
import tempfile
import zipfile
from pathlib import Path

app_id = os.environ.get("APP_BUNDLE_ID")
if not app_id:
    raise SystemExit("Build OCR components with make ocr-packs so they match the app identity.")
out = Path(".build/packages")
ocr = Path(".build/ocr")
ort = ocr / "onnxruntime-osx-arm64-1.22.0"
mlx = Path(".build/mlx/mlx/lib")


def package(kind, build, executable, library, resources, submission):
    name = "CropTack-" + kind
    with tempfile.TemporaryDirectory(dir=out) as tmp:
        root = Path(tmp) / (name + ".bundle")
        contents = root / "Contents"
        for directory in ("MacOS", "Frameworks", "Resources"):
            (contents / directory).mkdir(parents=True)
        shutil.copy2(executable, contents / "MacOS" / executable.name)
        shutil.copy2(library, contents / "Frameworks" / library.name)
        for path in resources + [ocr / "dict.txt", Path("Tools/PaddleOCR-LICENSE.txt")]:
            shutil.copy2(path, contents / "Resources" / path.name)
        # Keep attributions in the existing notice so the archive layout stays compatible.
        with (contents / "Resources" / "PaddleOCR-LICENSE.txt").open("a", encoding="utf-8") as notice:
            notice.write("\nCropTack uses PaddlePaddle PP-OCRv6 small detection and recognition models.\n")
            notice.write("CropTack extracted dict.txt from the recognition model configuration and appended a space.\n")
            if kind == "MLX":
                notice.write("CropTack converted the ONNX weights to packed Float16 (pp-mlx.bin) for MLX.\n")
            notice.write("CropTack OCR worker code is also distributed under Apache-2.0.\n")
        info = dict(CFBundleIdentifier=app_id + ".ocr." + kind.lower(),
                    CFBundlePackageType="BNDL", CFBundleExecutable=executable.name,
                    CFBundleVersion=str(build), SnapinOCRProtocol=1)
        (contents / "Info.plist").write_bytes(plistlib.dumps(info))
        subprocess.run(["bash", "Tools/sign.sh", root], check=True)
        # No paths or modes from the archive are used during extraction.
        # Records are unsigned big-endian byte lengths followed by exact bytes.
        archive = Path(tmp) / (name + ".snapocr")
        files = sorted(f for f in contents.rglob("*") if f.is_file())
        with gzip.open(archive, "wb", compresslevel=6) as stream:
            stream.write(b"SNAPOCR1")
            for file in files:
                if submission is not None:
                    submission.write(file, file.relative_to(tmp))
                stream.write(struct.pack(">I", file.stat().st_size))
                with file.open("rb") as source:
                    shutil.copyfileobj(source, stream)
        digest = hashlib.sha256()
        with archive.open("rb") as stream:
            for block in iter(lambda: stream.read(1024 * 1024), b""):
                digest.update(block)
        manifest = dict(build=build, bytes=archive.stat().st_size, sha256=digest.hexdigest())
        print(name, manifest, [f.name for f in files])
        archive.replace(out / archive.name)
        (out / (name + ".json")).write_text(json.dumps(manifest) + "\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--build", type=int, required=True)
    parser.add_argument("--output", type=Path, default=out)
    parser.add_argument("--notary-zip", type=Path, help="Archive the same signed bundles for Apple")
    args = parser.parse_args()
    out = args.output
    if args.build < 1:
        parser.error("OCR build must be positive")
    out.mkdir(parents=True, exist_ok=True)
    with (zipfile.ZipFile(args.notary_zip, "w", zipfile.ZIP_DEFLATED) if args.notary_zip else nullcontext()) as submission:
        package("MLX", args.build, mlx / "SnapinOCR", mlx / "libmlx.dylib",
                [ocr / "pp-mlx.bin", mlx / "mlx.metallib",
                 Path(".build/mlx/mlx_metal-0.32.5.dist-info/licenses/LICENSE")], submission)
        package("ONNX", args.build, ocr / "SnapinORT", ort / "lib/libonnxruntime.1.22.0.dylib",
                [ocr / "det.onnx", ocr / "rec.onnx", ort / "LICENSE", ort / "ThirdPartyNotices.txt"], submission)
