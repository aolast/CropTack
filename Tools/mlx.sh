#!/bin/bash
# Use the macOS 15 build even when building on newer systems.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/mlx
cd .build/mlx
wheel=mlx_metal-0.32.5-py3-none-macosx_15_0_arm64.whl
if [[ ! -s $wheel ]]; then
    curl -fsSL --retry 2 --max-time 180 "https://files.pythonhosted.org/packages/28/1a/7c90ef75e831b9cc8ce01b8461d04b05ce9579318c77723131e1097ddfc6/$wheel" -o "$wheel.tmp"
    mv "$wheel.tmp" "$wheel"
fi
echo "4d1803083d1d04092ebb0fdbc1e204bbc6c4c1ddce3732a2409b33ff3b04e26c  $wheel" | shasum -a 256 -c -
unzip -oq "$wheel"
