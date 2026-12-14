#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
python=.build/mlx-env/bin/python
if [[ ! -x "$python" ]] || ! "$python" -c 'import numpy, onnx' 2>/dev/null; then
    if ! command -v uv >/dev/null; then
        echo "Install uv or prepare .build/mlx-env with numpy and onnx." >&2
        exit 1
    fi
    export UV_CACHE_DIR="$PWD/.build/uv-cache" UV_PYTHON_INSTALL_DIR="$PWD/.build/uv-python"
    if [[ ! -x "$python" ]]; then uv venv --python 3.12 .build/mlx-env; fi
    uv pip install --python "$python" numpy==2.5.5 onnx==1.23.2
fi
"$python" Tools/generate_mlx.py
