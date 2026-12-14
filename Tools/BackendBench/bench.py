"""Run from the project root. One fresh process per backend and image."""
import ctypes as c
import json
import os
from pathlib import Path
import resource
import statistics
import subprocess
import sys
import time
import traceback

P = c.c_void_p
DIM = c.POINTER(c.c_int64)
INFER = c.CFUNCTYPE(P, c.c_int, P, c.c_int, c.c_int, DIM, DIM)


def setup_mlx(lib, half):
    from paddle_mlx import load, mx, np
    if not mx.metal.is_available() or mx.default_device() != mx.gpu:
        raise RuntimeError("MLX Metal GPU required")
    models = [load("rec", half), load("det", half)]

    @INFER
    def forward(det, ptr, w, h, rows, cols):
        try:
            data = np.ctypeslib.as_array((c.c_float * (3 * w * h)).from_address(ptr))
            output = models[det](mx.array(data.reshape(1, 3, h, w)))
            # Synchronize and retain the CPU view until Swift consumes it.
            forward.buffer = np.asarray(output)
            rows[0], cols[0] = output.shape[-2:]
            return forward.buffer.ctypes.data
        except Exception:
            traceback.print_exc()
            return None

    lib.setInference.argtypes = [INFER]
    lib.setInference.restype = None
    lib.setInference(forward)
    lib.callback = forward
    return mx


def measure(mode, path):
    start = time.perf_counter()
    adapter = "mlx" if mode.startswith("mlx") else "ort"
    lib = c.CDLL(f".build/bench-{adapter}.dylib")
    lib.trialOpen.argtypes, lib.trialOpen.restype = [c.c_char_p, c.c_int], P
    lib.trialRun.argtypes, lib.trialRun.restype = [P], P
    lib.trialClose.argtypes, lib.trialClose.restype = [P], None
    lib.trialPeakFootprint.argtypes, lib.trialPeakFootprint.restype = [], c.c_uint64
    free = c.CDLL(None).free
    free.argtypes, free.restype = [P], None
    if adapter == "mlx":
        mx = setup_mlx(lib, "16" in mode)
    handle = lib.trialOpen(os.fsencode(path), int("dynamic" not in mode))
    if not handle:
        raise RuntimeError("Model or image initialization failed")

    def run():
        ptr = lib.trialRun(handle)
        if not ptr:
            raise RuntimeError("OCR failed")
        try:
            return c.string_at(ptr).decode("utf8")
        finally:
            free(ptr)

    try:
        result = run()
        first = (time.perf_counter() - start) * 1000
        if not result: raise RuntimeError("Empty text")
        times, cpu = [], []
        for i in range(2 + int(os.getenv("RUNS", "15"))):
            before = time.process_time()
            t = time.perf_counter()
            text = run()
            elapsed = (time.perf_counter() - t) * 1000
            used = (time.process_time() - before) * 1000
            if text != result: raise RuntimeError("Inconsistent recognition")
            if i >= 2:
                times.append(elapsed)
                cpu.append(used)
        peak = lib.trialPeakFootprint()
        if not peak: raise RuntimeError("Cannot measure process footprint")
        return dict(mode=mode, first_ms=round(first, 1), warm_ms=round(statistics.median(times), 2),
                    footprint_mib=round(peak / 2**20, 1),
                    mlx_peak_mib=round(mx.get_peak_memory() / 2**20, 1) if adapter == "mlx" else None,
                    cpu_ms=round(statistics.median(cpu), 2),
                    peak_rss_mib=round(resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 2**20, 1),
                    text=result, samples_ms=times)
    finally:
        lib.trialClose(handle)


if __name__ == "__main__":
    if sys.argv[1] == "--worker":
        print(json.dumps(measure(*sys.argv[2:])))
    else:
        modes = os.getenv("MODES", "coreml mlx32 mlx16 mlx32-dynamic mlx16-dynamic cpu-dynamic").split()
        allowed = {"coreml", "mlx32", "mlx16", "mlx32-dynamic", "mlx16-dynamic", "cpu-dynamic"}
        if not modes or not set(modes) <= allowed: raise ValueError(modes)
        mismatched = False
        for path in sys.argv[1:]:
            print(Path(path).name, flush=True)
            ref = {
                ".build/ocr-bilingual.png": "Snapin Hello World\n截图文字测试",
                ".build/ocr-dense.png": "\n".join(["Snapin 文字识别测试 0123456789 · Select and copy text in screenshots."] * 12),
            }.get(path)
            for mode in modes:
                out = subprocess.check_output([sys.executable, __file__, "--worker", mode, path])
                row = json.loads(out)
                text = row.pop("text")
                row.pop("samples_ms")
                if ref is None: ref = text
                mismatched |= text != ref
                print(row, "exact" if text == ref else "different", len(text.splitlines()),
                      repr(text[:115]), flush=True)
        if mismatched:
            sys.exit("OCR text differs. Inspect the affected cases before comparing speeds.")
