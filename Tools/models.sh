#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build/ocr
cd .build/ocr
fetch() {
    if [ ! -s "$1" ]; then
        curl --retry 2 --max-time 180 -fsSL "$2" -o "$1.tmp"
        mv "$1.tmp" "$1"
    fi
}
for model in det rec; do
    revision=28fe5895c24fd108c19eb3e8479f4ab385fbfc62
    if [ "$model" = rec ]; then revision=b8f84f0b80c529de40b4fbb3544b84fa7233a513; fi
    for ext in yml onnx; do
        fetch "$model.$ext" "https://huggingface.co/PaddlePaddle/PP-OCRv6_small_${model}_onnx/resolve/$revision/inference.$ext"
    done
done
fetch runtime.tgz https://github.com/microsoft/onnxruntime/releases/download/v1.22.0/onnxruntime-osx-arm64-1.22.0.tgz
shasum -a 256 -c ../../Tools/models.sha256
tar -xzf runtime.tgz
python3 - <<'PY'
from pathlib import Path
lines = Path("rec.yml").read_text().split("\n")[43:]
chars = []
for line in lines:
    if not line: continue
    assert line.startswith("  - "), line
    char = line[4:]
    if char.startswith("'"): char = char[1:-1].replace("''", "'")
    assert len(char)==1, repr(char)
    chars.append(char)
Path("dict.txt").write_text("\n".join(chars + [" "]))
PY
