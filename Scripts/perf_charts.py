#!/usr/bin/env python3
"""Charts for a Scripts/perf_matrix.py run directory (needs matplotlib).

    Scripts/perf_charts.py <run dir> [--metric min|avg|p95] [--match TEXT]

Writes into the run directory:
  times.png   GPU ms per frame for every build, one group per job/variant
              (bar = median over launches, whisker = fastest to slowest launch,
              dashed lines at 120, 90 and 60 fps)
  delta.png   each candidate's change against the first build, in percent
              (solid = separated on every launch, hatched = within noise)
"""
import argparse
import json
import pathlib
import statistics

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

COLORS = ["#4C6EF5", "#F08C00", "#2F9E44", "#E03131", "#7048E8", "#1098AD", "#868E96", "#D6336C"]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("dir")
    parser.add_argument("--metric", default="min", choices=["min", "avg", "p95"])
    parser.add_argument("--match", default="", help="only rows whose job/variant contains this")
    args = parser.parse_args()
    out = pathlib.Path(args.dir)
    summary = json.load(open(out / "summary.json"))
    labels = summary["labels"]
    base = labels[0]

    rows, seen = [], set()
    for r in summary["rows"]:
        key = (r["job"], r["variant"])
        name = f'{r["job"]} · {r["variant"]}'
        if args.match and args.match not in name:
            continue
        if key not in seen:
            seen.add(key)
            rows.append({"name": name, "size": r["size"], "data": {base: r[base]}, "verdict": {}, "delta": {}})
        row = next(x for x in rows if x["name"] == name)
        cand = r.get("candidate")
        if cand:
            row["data"][cand] = r[cand]
            row["verdict"][cand] = r["verdict"]
            row["delta"][cand] = r["deltaMinPct"]
    if not rows:
        raise SystemExit("no rows")

    height = max(4.0, 0.42 * len(rows) * max(1, len(labels)) * 0.55 + 1.5)
    fig, ax = plt.subplots(figsize=(12, height))
    band = 0.8 / len(labels)
    for i, label in enumerate(labels):
        ys, meds, lo, hi = [], [], [], []
        for n, row in enumerate(rows):
            values = (row["data"].get(label) or {}).get(args.metric)
            if not values:
                continue
            m = statistics.median(values)
            ys.append(n + i * band); meds.append(m); lo.append(m - min(values)); hi.append(max(values) - m)
        ax.barh(ys, meds, height=band * 0.9, xerr=[lo, hi], color=COLORS[i % len(COLORS)], label=label,
                error_kw={"elinewidth": 1, "capsize": 2, "ecolor": "#343A40"})
    ax.set_yticks([n + band * (len(labels) - 1) / 2 for n in range(len(rows))])
    ax.set_yticklabels([f'{r["name"]}  [{r["size"]}]' for r in rows], fontsize=8)
    ax.invert_yaxis()
    for fps, style in ((120, ":"), (90, "--"), (60, "-.")):
        ax.axvline(1000.0 / fps, color="#495057", linestyle=style, linewidth=0.8)
        ax.text(1000.0 / fps, -0.7, f"{fps} fps", fontsize=7, ha="center", color="#495057")
    ax.set_xlabel(f"GPU ms per frame ({args.metric}; median over launches, whisker = launch range)")
    ax.set_title(f'{summary["run"]}: frame time by configuration')
    ax.legend(fontsize=8, loc="lower right")
    ax.grid(axis="x", alpha=0.25)
    fig.tight_layout()
    fig.savefig(out / "times.png", dpi=150)
    plt.close(fig)

    cands = labels[1:]
    if cands:
        fig, ax = plt.subplots(figsize=(12, height))
        band = 0.8 / len(cands)
        for i, label in enumerate(cands):
            for n, row in enumerate(rows):
                if label not in row["delta"]:
                    continue
                solid = not row["verdict"][label].startswith("same")
                ax.barh(n + i * band, row["delta"][label], height=band * 0.9, color=COLORS[(i + 1) % len(COLORS)],
                        alpha=1.0 if solid else 0.35, hatch=None if solid else "//",
                        label=label if n == 0 else None)
        ax.axvline(0, color="#212529", linewidth=0.8)
        ax.set_yticks([n + band * (len(cands) - 1) / 2 for n in range(len(rows))])
        ax.set_yticklabels([r["name"] for r in rows], fontsize=8)
        ax.invert_yaxis()
        ax.set_xlabel(f"change in fastest-frame GPU ms vs {base}, percent (negative = faster; hatched = within launch noise)")
        ax.set_title(f'{summary["run"]}: change against {base}')
        ax.legend(fontsize=8, loc="lower right")
        ax.grid(axis="x", alpha=0.25)
        fig.tight_layout()
        fig.savefig(out / "delta.png", dpi=150)
        plt.close(fig)
    print(f"wrote charts into {out}")


if __name__ == "__main__":
    main()
