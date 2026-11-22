#!/usr/bin/env python3
"""Report production Swift reduction independently of test/script reduction."""

import json
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
BASELINE = ROOT / "Context" / "SwiftRefactorBaseline.json"


def measure(paths):
    result = {}
    for path in sorted(paths):
        text = path.read_text()
        lines = text.splitlines()
        result[str(path.relative_to(ROOT))] = {
            "lines": len(lines),
            "nonblank": sum(bool(line.strip()) for line in lines),
            "bytes": len(text.encode()),
        }
    return result


def production_paths():
    return list((ROOT / "Threshold").rglob("*.swift")) + [
        path for path in (ROOT / "ThresholdQuickLook").rglob("*.swift")
        if "Tests" not in path.relative_to(ROOT / "ThresholdQuickLook").parts
    ] + list((ROOT / "Sources").rglob("*.swift"))


def totals(files):
    return {key: sum(file[key] for file in files.values())
            for key in ("lines", "nonblank", "bytes")}


def main():
    baseline = json.loads(BASELINE.read_text())
    current = measure(production_paths())
    before, after = totals(baseline["production"]), totals(current)
    print(f"Baseline: {len(baseline['production']):,} production Swift files")
    print(f"Current:  {len(current):,} production Swift files")
    for key in ("lines", "nonblank", "bytes"):
        removed = before[key] - after[key]
        print(f"{key:9} {before[key]:>10,} -> {after[key]:>10,}"
              f"  net removed {removed:>8,} ({removed / before[key]:.2%})")
    target = before["lines"] * 60 // 100
    print(f"40% target: <= {target:,} lines; "
          f"{max(0, after['lines'] - target):,} further lines to remove")
    tests = list((ROOT / "ThresholdTests").rglob("*.swift")) + list(
        (ROOT / "ThresholdQuickLook" / "Tests").rglob("*.swift"))
    print(f"Tests (separate): {totals(measure(tests))['lines']:,} lines")
    print("Changed production files relative to the refactor baseline:")
    for name in sorted(current.keys() | baseline["production"].keys()):
        old = baseline["production"].get(name, {}).get("lines", 0)
        new = current.get(name, {}).get("lines", 0)
        if old != new:
            print(f"  {new - old:+6,}  {name}")


if __name__ == "__main__":
    main()
