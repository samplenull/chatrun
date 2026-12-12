"""Pool benchmark samples by mode. All percentiles use nearest ranks."""
import collections
import math
from pathlib import Path
import sys

modes = ("base", "off", "sweep", "aurora")
measurements = collections.defaultdict(lambda: collections.defaultdict(list))
for mode in modes:
    logs = sorted(Path(sys.argv[1]).glob(f"{mode}-*.log"))
    if not logs:
        raise SystemExit(f"Missing {mode}")
    for path in logs:
        lines = path.read_text().splitlines()
        if f"{mode} PASS" not in lines:
            raise SystemExit(f"Incomplete run: {path}")
        for line in lines:
            if not line.startswith(mode + " "):
                continue
            _, key, *args = line.split()
            if key == "samples":
                measurements[args[0]][mode].extend(map(float, args[1].split(",")))
            elif args and args[0] == "wall_s":
                for name, value in zip(args[::2], args[1::2]):
                    measurements[f"{key}.{name}"][mode].append(float(value))
            elif key == "first":
                measurements[f"first.{args[0]}"][mode].append(float(args[1]))
            elif key == "WindowServer_s":
                measurements[key][mode].append(float(args[0]))
            elif key == "bursts":
                measurements[key][mode].append(float(args[0]))
                if float(args[4]) >= 0:
                    measurements["bake_ms"][mode].append(float(args[4]))


def summary(values):
    if not values:
        return "—"
    values.sort()
    p50, p95 = [values[math.ceil(len(values)*q)-1] for q in (0.50, 0.95)]
    return f"{p50:.2f} / {p95:.2f} ({len(values)})"


print("| Metric | Base | Off | Sweep | Aurora |")
print("|---|---:|---:|---:|---:|")
for metric, values in measurements.items():
    print("|", metric, "|", " | ".join(summary(values[m]) for m in modes), "|")
