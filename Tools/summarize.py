"""Summarize the cold inference and the five warm inferences from Tools/profile.sh."""
from pathlib import Path
from statistics import median
from collections import Counter
import re

root = Path(__file__).resolve().parents[1] / ".build" / "profiles"
print("mode                init  cold  warm   det   rec decode   CPU  MiB  same  diff")
for path in sorted(root.glob("*.log")):
    raw = path.read_text()
    metrics = [[int(x) for x in m] for m in re.findall(r"(?:paddle|coreml) \d wall ms (\d+) cpu ms (\d+) peak MiB (\d+)", raw)]
    runs = re.findall(r"run (det|rec) (\d+)x\d+ \d+x\d+ ([\d.]+) ms", raw)
    if len(metrics) != 6 or len(runs) != 78:
        print(path.stem, "incomplete")
        continue
    init = sum(map(float, re.findall(r"init (?:det|rec) ([\d.]+) ms", raw)))
    decode = [float(s) for s in re.findall(r"^decode ([\d.]+)", raw, re.M)]
    warm, cpu, _ = zip(*metrics[1:])
    det, rec, same, diff = [], [], [], []
    for i in range(13, len(runs), 13):
        det.append(float(runs[i][2]))
        rec.append(sum(float(row[2]) for row in runs[i+1:i+13]))
        for j in range(i+2, i+13):
            (same if runs[j][1] == runs[j-1][1] else diff).append(float(runs[j][2]))
    print(f"{path.stem:18} {init:5.0f} {metrics[0][0]:5} {median(warm):5} {median(det):5.0f} {median(rec):5.0f} {median(decode[1:]):6.1f} {median(cpu):5} {metrics[-1][-1]:4} {median(same or [0]):5.1f} {median(diff or [0]):5.1f}")
    if "plan" in path.name:
        print(Counter(re.findall(r"Device Usage: ([^:,]+)",raw)))
        print("partitions, nodes, covered", re.findall(r"partitions supported by CoreML: (\d+) number of nodes in the graph: (\d+) number of nodes supported by CoreML: (\d+)", raw))
