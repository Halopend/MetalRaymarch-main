#!/usr/bin/env python3
"""Repeated-launch performance matrix for the Mac benchmark harness.

One harness launch is one sample. Frame times on this renderer move between
launches (GPU clock scaling, background GPU load, see Context/PERF_PUSH.md), so a single
before/after pair cannot tell a 3% win from noise. This driver runs a benchmark
plan several times per build, alternating builds launch by launch so drift hits
both equally, and reports each job's distribution over launches.

    Scripts/perf_matrix.py run --app base=/path/A/Threshold.app \\
        [--app cand=/path/B/Threshold.app] --plan Baselines/perf-matrix/plan.json \\
        --launches 5 --out Baselines/perf-matrix/runs/<name>
    Scripts/perf_matrix.py report Baselines/perf-matrix/runs/<name>

The two "builds" may be one app launched two ways: give the same path under two
labels and set a harness switch for one of them with --app-env cand:KEY=VALUE.

A plan is a MacBenchmarkHarness plan (see that file) plus one driver-only key:
    "stage": ["Threshold/Examples/Scenes/Start_E8203424.thresh", ...]
the scene files copied into the hermetic store the launches read.

Verdict rule for a two-build run, per job and variant, on the fastest frame of
each launch (gpuMsMin, the figure that holds between launches):
    FASTER / SLOWER  every launch of one build beats every launch of the other
                     and the medians differ by at least --min-delta percent
    same             otherwise
With 5 launches a side, complete separation happens by chance 2 times in 252.
Step counts and PNGs are deterministic, so any difference there is reported as
a behaviour change, never as noise.

Exit: 0 = ran, 2 = harness failure, 3 = with --fail-on-slower and a SLOWER row.
"""

import argparse
import hashlib
import json
import os
import pathlib
import shutil
import statistics
import subprocess
import sys
import tempfile
import time

REPO = pathlib.Path(__file__).resolve().parent.parent


def median(values):
    return statistics.median(values) if values else 0.0


def run_launch(app, plan_path, store, out_json, png_dir, log_path, extra_env):
    binary = pathlib.Path(app) / "Contents" / "MacOS" / "Threshold"
    if not binary.exists():
        sys.exit(f"FATAL: no executable at {binary}")
    env = dict(os.environ)
    env.update({
        "THRESHOLD_BENCHMARK": "1",
        "THRESHOLD_BENCHMARK_PLAN": str(plan_path),
        "THRESHOLD_BENCHMARK_STORE_ROOT": str(store),
        "THRESHOLD_BENCHMARK_OUT": str(out_json),
        "THRESHOLD_BENCHMARK_PNG_DIR": str(png_dir),
    })
    env.update(extra_env)
    started = time.time()
    with open(log_path, "w") as log:
        proc = subprocess.run([str(binary)], env=env, stdout=subprocess.DEVNULL, stderr=log)
    lines = [l.rstrip("\n") for l in open(log_path, errors="replace") if "[bench]" in l]
    problems = [l.split("[bench]", 1)[1].strip() for l in lines if "FATAL" in l or "WARN" in l or "FAILED" in l]
    if proc.returncode != 0 or not pathlib.Path(out_json).exists():
        tail = "\n".join(lines[-15:])
        sys.exit(f"FATAL: launch failed (exit {proc.returncode}), log {log_path}\n{tail}")
    return time.time() - started, problems


def cmd_run(args):
    apps = []
    for spec in args.app:
        label, _, path = spec.partition("=")
        if not path:
            sys.exit(f"--app wants label=/path/Threshold.app, got '{spec}'")
        apps.append((label, pathlib.Path(path).resolve()))
    if len({label for label, _ in apps}) != len(apps) or not 1 <= len(apps) <= 8:
        sys.exit("give one to eight --app, with different labels")

    out = pathlib.Path(args.out).resolve()
    if out.exists() and any(out.iterdir()):
        sys.exit(f"FATAL: {out} is not empty; pick a new run directory")
    out.mkdir(parents=True, exist_ok=True)
    plan_src = pathlib.Path(args.plan).resolve()
    plan = json.load(open(plan_src))
    shutil.copy(plan_src, out / "plan.json")

    extra_env = {}
    for pair in args.env:
        key, _, value = pair.partition("=")
        extra_env[key] = value
    app_env = {label: {} for label, _ in apps}
    for spec in args.app_env:
        label, _, pair = spec.partition(":")
        key, _, value = pair.partition("=")
        if label not in app_env or not key:
            sys.exit(f"--app-env wants label:KEY=VALUE for a known label, got '{spec}'")
        app_env[label][key] = value

    with tempfile.TemporaryDirectory(prefix="threshold-perf-") as work:
        store = pathlib.Path(work) / "store"
        (store / "Scenes").mkdir(parents=True)
        for rel in plan.get("stage", []):
            src = REPO / rel
            if not src.exists():
                sys.exit(f"FATAL: staged scene missing: {rel}")
            shutil.copy(src, store / "Scenes" / src.name)

        if args.cooldown > 0:
            print(f"==> cooling down {args.cooldown}s (runs right after a build read 20-40% slow)", flush=True)
            time.sleep(args.cooldown)

        problems = {}
        for launch in range(args.launches):
            # Alternate which build goes first so a drift inside a round
            # does not always favour the same build.
            shift = launch % len(apps)
            order = apps[shift:] + apps[:shift]
            if launch % 2: order = list(reversed(order))
            for label, app in order:
                side = out / label
                side.mkdir(exist_ok=True)
                seconds, found = run_launch(
                    app, out / "plan.json", store,
                    side / f"launch-{launch}.json", side / f"png-{launch}",
                    side / f"launch-{launch}.log", {**extra_env, **app_env[label]})
                for p in found:
                    problems.setdefault(label, set()).add(p)
                print(f"==> {label} launch {launch + 1}/{args.launches} done in {seconds:.0f}s", flush=True)
                if args.gap > 0:
                    time.sleep(args.gap)

    meta = {
        "apps": {label: str(app) for label, app in apps},
        "launches": args.launches,
        "env": extra_env,
        "appEnv": app_env,
        "problems": {label: sorted(v) for label, v in problems.items()},
        "minDeltaPct": args.min_delta,
    }
    json.dump(meta, open(out / "run.json", "w"), indent=2, sort_keys=True)
    return report(out, fail_on_slower=args.fail_on_slower)


def load_side(side_dir):
    """rows[(job, variant)] = {"min": [...], "avg": [...], "p95": [...], "steps": [...], "path": str, "size": str}"""
    rows, meta, pngs = {}, {}, {}
    for path in sorted(side_dir.glob("launch-*.json")):
        launch = path.stem.split("-")[1]
        data = json.load(open(path))
        meta = {k: data.get(k) for k in ("gitSHA", "gitDirty", "deviceModel", "osVersion", "buildNumber")}
        for job in data["jobs"]:
            m = job["metrics"]
            size = f'{m["drawableWidth"]}x{m["drawableHeight"]}'
            entries = [("native", m["gpuMsMin"], m["gpuMsAvg"], m["gpuMsP95"], m.get("cpuEncodeMsAvg", 0.0), "Direct")]
            for u in job.get("upscale") or []:
                entries.append((u["spec"], u["gpuMsMin"], u["gpuMsAvg"], u["gpuMsP95"], 0.0, u["path"]))
            for variant, lo, avg, p95, cpu, rpath in entries:
                row = rows.setdefault((job["name"], variant), {
                    "min": [], "avg": [], "p95": [], "cpu": [], "steps": [], "paths": set(), "size": size,
                    "scene": job["scene"]})
                row["min"].append(lo); row["avg"].append(avg); row["p95"].append(p95)
                row["cpu"].append(cpu); row["paths"].add(rpath)
                if variant == "native":
                    row["steps"].append(round(m["iterationsAvg"], 3))
        for png in sorted((side_dir / f"png-{launch}").glob("*.png")):
            digest = hashlib.sha256(png.read_bytes()).hexdigest()
            pngs.setdefault(png.name, []).append((digest, png))
    return rows, meta, pngs


def pixel_diff(a, b):
    """(differing pixels, max channel delta) or None without Pillow + numpy."""
    try:
        import numpy
        from PIL import Image
    except ImportError:
        return None
    x = numpy.asarray(Image.open(a).convert("RGB"), dtype=numpy.int16)
    y = numpy.asarray(Image.open(b).convert("RGB"), dtype=numpy.int16)
    if x.shape != y.shape:
        return (-1, 255)
    d = numpy.abs(x - y)
    return (int((d.max(axis=2) > 0).sum()), int(d.max()))


def verdict(a, b, min_delta_pct):
    delta = 100.0 * (median(b) - median(a)) / median(a) if median(a) > 0 else 0.0
    if max(b) < min(a) and delta <= -min_delta_pct:
        return delta, "FASTER"
    if min(b) > max(a) and delta >= min_delta_pct:
        return delta, "SLOWER"
    return delta, "same"


def spread_pct(values):
    return 100.0 * (max(values) - min(values)) / median(values) if values and median(values) > 0 else 0.0


def report(out, fail_on_slower=False):
    out = pathlib.Path(out).resolve()
    meta = json.load(open(out / "run.json"))
    labels = list(meta["apps"].keys())
    sides = {label: load_side(out / label) for label in labels}
    min_delta = float(meta.get("minDeltaPct", 1.0))

    lines = [f"# Perf matrix — {out.name}", ""]
    for label in labels:
        m = sides[label][1]
        dirty = "+dirty" if m.get("gitDirty") else ""
        lines.append(f"- **{label}**: `{m.get('gitSHA')}{dirty}` · {m.get('deviceModel')} · macOS {m.get('osVersion')}")
    lines.append(f"- {meta['launches']} launches per build, alternated. Times are GPU ms per frame "
                 f"(command buffer start to end); `min` is each launch's fastest frame, "
                 f"`avg`/`p95` over its measured frames; cells show the median over launches.")
    if meta.get("env"):
        lines.append(f"- extra env: `{json.dumps(meta['env'], sort_keys=True)}`")
    for label, env in (meta.get("appEnv") or {}).items():
        if env:
            lines.append(f"- {label} only: `{json.dumps(env, sort_keys=True)}`")
    lines.append("")

    summary = {"run": out.name, "labels": labels, "rows": []}
    base_rows = sides[labels[0]][0]
    slower = 0
    if len(labels) == 1:
        lines += ["| job | variant | size | path | min | avg | p95 | fps@avg | launch spread (min) | steps |",
                  "|---|---|---|---|---|---|---|---|---|---|"]
        for (job, variant), r in base_rows.items():
            avg = median(r["avg"])
            lines.append(f"| {job} | {variant} | {r['size']} | {'/'.join(sorted(r['paths']))} | {median(r['min']):.2f} | "
                         f"{avg:.2f} | {median(r['p95']):.2f} | {1000.0 / avg if avg > 0 else 0:.0f} | "
                         f"{spread_pct(r['min']):.1f}% | {median(r['steps']) if r['steps'] else 0:.2f} |")
            summary["rows"].append({"job": job, "variant": variant, "size": r["size"], "scene": r["scene"],
                                    "paths": sorted(r["paths"]),
                                    labels[0]: {k: r[k] for k in ("min", "avg", "p95", "cpu", "steps")}})
    for b_label in labels[1:]:
        a_label = labels[0]
        cand_rows = sides[b_label][0]
        lines += ['', f'## {b_label} vs {a_label}', '']
        lines += [f"| job | variant | size | {a_label} min | {b_label} min | Δ min | verdict | "
                  f"{a_label} avg | {b_label} avg | Δ avg | {a_label} p95 | {b_label} p95 | spread {a_label}/{b_label} | steps |",
                  "|---|---|---|---|---|---|---|---|---|---|---|---|---|---|"]
        for key, a in base_rows.items():
            b = cand_rows.get(key)
            if b is None:
                lines.append(f"| {key[0]} | {key[1]} | {a['size']} | {median(a['min']):.2f} | — | — | MISSING in {b_label} |||||||")
                continue
            d_min, v = verdict(a["min"], b["min"], min_delta)
            d_avg = 100.0 * (median(b["avg"]) - median(a["avg"])) / median(a["avg"]) if median(a["avg"]) > 0 else 0.0
            if a["paths"] != b["paths"]:
                v += f" (path {'/'.join(sorted(a['paths']))} vs {'/'.join(sorted(b['paths']))})"
            steps = ""
            if a["steps"] or b["steps"]:
                sa, sb = median(a["steps"]), median(b["steps"])
                steps = f"{sa:.2f}" if abs(sa - sb) < 0.005 else f"{sa:.2f} → {sb:.2f} CHANGED"
            slower += v.startswith("SLOWER")
            lines.append(f"| {key[0]} | {key[1]} | {a['size']} | {median(a['min']):.2f} | {median(b['min']):.2f} | "
                         f"{d_min:+.1f}% | {v} | {median(a['avg']):.2f} | {median(b['avg']):.2f} | {d_avg:+.1f}% | "
                         f"{median(a['p95']):.2f} | {median(b['p95']):.2f} | "
                         f"{spread_pct(a['min']):.1f}% / {spread_pct(b['min']):.1f}% | {steps} |")
            summary["rows"].append({"candidate": b_label, "job": key[0], "variant": key[1], "size": a["size"], "scene": a["scene"],
                                    "deltaMinPct": d_min, "deltaAvgPct": d_avg, "verdict": v,
                                    a_label: {k: a[k] for k in ("min", "avg", "p95", "cpu", "steps")},
                                    b_label: {k: b[k] for k in ("min", "avg", "p95", "cpu", "steps")}})

    # Images: deterministic captures must agree between launches of one build;
    # between builds a difference is a visual change to look at.
    lines += ["", "## Captures", ""]
    image_notes = []
    for label in labels:
        for name, shots in sides[label][2].items():
            if len({digest for digest, _ in shots}) > 1:
                image_notes.append(f"- {label}: `{name}` differs between launches of the same build (not deterministic)")
    for other in labels[1:]:
        a_png, b_png = sides[labels[0]][2], sides[other][2]
        same = 0
        for name in sorted(a_png):
            if name not in b_png:
                continue
            if a_png[name][0][0] == b_png[name][0][0]:
                same += 1
                continue
            diff = pixel_diff(a_png[name][0][1], b_png[name][0][1])
            detail = "pixel diff needs Pillow + numpy" if diff is None else f"{diff[0]} px differ, max channel delta {diff[1]}/255"
            image_notes.append(f"- `{name}`: {labels[0]} vs {other} differ ({detail})")
        image_notes.append(f"- {same}/{len(a_png)} captures byte-identical between {labels[0]} and {other}")
    lines += image_notes or ["- every capture identical across launches"]
    summary["captures"] = image_notes

    problems = meta.get("problems") or {}
    if any(problems.values()):
        lines += ["", "## Harness warnings", ""]
        for label, items in problems.items():
            lines += [f"- {label}: {item}" for item in items]
    summary["problems"] = problems

    text = "\n".join(lines) + "\n"
    (out / "REPORT.md").write_text(text)
    json.dump(summary, open(out / "summary.json", "w"), indent=1, sort_keys=True)
    print(text)
    return 3 if (fail_on_slower and slower) else 0


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    run = sub.add_parser("run")
    run.add_argument("--app", action="append", required=True, help="label=/path/Threshold.app (once or twice)")
    run.add_argument("--plan", required=True)
    run.add_argument("--out", required=True)
    run.add_argument("--launches", type=int, default=5)
    run.add_argument("--cooldown", type=int, default=0, help="seconds to wait before the first launch")
    run.add_argument("--gap", type=float, default=2.0, help="seconds between launches")
    run.add_argument("--min-delta", type=float, default=1.0, help="percent a separated median must move to count")
    run.add_argument("--env", action="append", default=[], help="extra KEY=VALUE for every launch")
    run.add_argument("--app-env", action="append", default=[], help="label:KEY=VALUE for one build's launches")
    run.add_argument("--fail-on-slower", action="store_true")
    rep = sub.add_parser("report")
    rep.add_argument("dir")
    rep.add_argument("--fail-on-slower", action="store_true")
    args = parser.parse_args()
    if args.command == "run":
        sys.exit(cmd_run(args))
    sys.exit(report(args.dir, fail_on_slower=args.fail_on_slower))


if __name__ == "__main__":
    main()
