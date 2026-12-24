#!/usr/bin/env python3
"""Formula against transform stack: the same shape made two ways, timed.

Internal benchmark, not an app feature. Each pair in a pairs file names two
scene files that show one shape from one view:

    A  the shape as a single condensed distance-estimator formula
    B  the shape as a primitive plus a transform-stack group

For each pair this reports GPU ms per frame for A and B, the ratio B/A, march
steps for each and how far apart the two pictures are. It answers two
questions: can a shape move to primitives yet, and how much faster does the
transform system have to get.

    Scripts/perf_pairs.py run [--label NAME] [--launches 5] [--only menger-6,...]
    Scripts/perf_pairs.py run --label NAME --set shadows=false    # primary march alone
    Scripts/perf_pairs.py report Baselines/perf-matrix/runs/pairs-<label>

Defaults: the Debug app in .build/DerivedData, Benchmarks/TransformPairs/pairs.json,
output in Baselines/perf-matrix/runs/pairs-<label> (local, untracked).

It needs a Debug build: the private scene store the launches read and the
picture comparison are both compiled only into Debug.

One app launch times ONE pair and is one sample of that pair. `--launches N`
gives every pair N launches. Even launches run A then B, odd ones B then A.
Before the two measured jobs a launch runs a short priming job on the scene of
its second side, which is not measured, so that both measured jobs follow
their partner's scene and neither is the first thing the app draws. Two things
make one pair the unit:

  * scene state survives a scene load (the march's warm start), so a job is
    only comparable when it follows its own partner;
  * a launch's timing turns noisy about half a minute in, and one pair ends
    before that.

Every launch is checked before its numbers are used: all jobs present, every
measured frame on the parameter-literal pipeline, a picture comparison on the
pair, both captures written, the safety bubble in the state the scene file
authors, and no WARN / FATAL / FAILED line in the launch log. A launch that
fails any of these is marked failed, its pair gets no figures, and the command
exits 2. `report` applies the same checks to the files it finds, so a run
directory with launches missing also exits 2. A launch that runs longer than
`--launch-timeout` seconds is stopped and counts as failed.

Python 3 standard library only. Exit: 0 = every launch of every pair passed,
2 = a launch failed its checks or timed out, a pair was not measured, the app
failed, or the inputs are wrong.
"""

import argparse
import gzip
import hashlib
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import perf_matrix  # noqa: E402  (launch machinery, median, verdict, spread)

REPO = perf_matrix.REPO
DEFAULT_APP = REPO / ".build/DerivedData/Build/Products/Debug/Threshold.app"
DEFAULT_PAIRS = REPO / "Benchmarks/TransformPairs/pairs.json"
DEFAULT_RUNS = REPO / "Baselines/perf-matrix/runs"

# Scene fields that are the geometry, the one thing a pair may differ in, or
# that identify the file. Anything else differing between A and B is reported.
GEOMETRY_KEYS = {
    "name", "id", "createdAt", "updatedAt", "tags", "rating",
    "fractalType", "formulaParamValues", "spaceWarpOps", "embeddedFormula",
    "sceneState.geometry.fractalType", "sceneState.geometry.formulaParamValues",
    "sceneState.space.warpStack",
}

# Shape closeness: of the 8x8-pixel blocks that show something in either
# capture (not background in at least one of the two), the share whose mean colour differs by more
# than 16 of 255 steps in some channel. Averaging over a block first removes
# texture finer than the block, which two correct renderings of one shape
# sample differently, and leaves outline, holes, lighting and shadow. The
# denominator leaves the empty background out, so a small shape is judged as
# strictly as a large one. Plain cut-offs, stated in the report; the
# comparisons they were set from are in Benchmarks/TransformPairs/README.md.
SAME_SHAPE_PCT = 2.0
CLOSE_SHAPE_PCT = 30.0

# The priming job of a launch: the second side's scene, drawn briefly and not
# measured, before the two measured jobs.
PRIME = "prime"
PRIME_JOB = {"frames": 8, "warmup": 60, "png": False}

# cpuEncodeMsAvg is about 0.1 ms in a clean launch and about 1 ms once a
# launch has turned noisy; above this a job's frame times read high.
NOISY_CPU_ENCODE_MS = 0.5

# A job's average frame is 1 to 5% above its fastest in a quiet launch. When
# something else uses the machine the average rises, and a frame of 15 ms or
# more no longer has one undisturbed sample, so its fastest frame reads high.
NOISY_AVG_OVER_MIN_PCT = 8.0

# Launch-log lines that mean a job did not measure what the plan asked for.
BAD_LOG_WORDS = ("WARN", "FATAL", "FAILED")
BAD_LOG_PHRASES = ("scene not found", "did not apply", "NOT READY", "missed the warmup deadline")

DEFAULT_PATH = "general group path"


def fatal(message):
    print(f"FATAL: {message}", file=sys.stderr)
    sys.exit(2)


def read_scene(path):
    raw = pathlib.Path(path).read_bytes()
    if raw[:2] == b"\x1f\x8b":
        raw = gzip.decompress(raw)
    return json.loads(raw)


def flatten(node, prefix=""):
    """Leaf values by dotted path. Lists are leaves: they compare whole."""
    out = {}
    for key, value in node.items():
        path = f"{prefix}{key}"
        if isinstance(value, dict) and path not in GEOMETRY_KEYS:
            out.update(flatten(value, path + "."))
        else:
            out[path] = value
    return out


def non_geometry_differences(a, b):
    fa, fb = flatten(a), flatten(b)
    return sorted(k for k in set(fa) | set(fb)
                  if k not in GEOMETRY_KEYS and fa.get(k) != fb.get(k))


def pass_count_check(a, b):
    """(ok or None, sentence): does B's main group repeat as often as A iterates?

    The main group is the enabled group with the most passes (the first one on
    a tie). None means the files do not have the structure to tell."""
    iterations = a.get("fractalIterations")
    if iterations is None:
        iterations = ((a.get("sceneState") or {}).get("quality") or {}).get("baseFractalIterations")
    ops = b.get("spaceWarpOps")
    if ops is None:
        ops = ((b.get("sceneState") or {}).get("space") or {}).get("warpStack")
    groups = {}
    for op in ops or []:
        if op.get("isEnabled", True) and op.get("groupID") and op.get("groupIterations") is not None:
            groups.setdefault(op["groupID"], (op.get("groupName") or "unnamed", int(op["groupIterations"])))
    if iterations is None:
        return None, "pass counts not checked: A states no iteration count"
    if not groups:
        return None, "pass counts not checked: B has no enabled transform group with a pass count"
    name, passes = max(groups.values(), key=lambda g: g[1])
    if passes == int(iterations):
        return True, f"A {iterations} iterations = B group \"{name}\" {passes} passes"
    return False, f"PASS COUNT MISMATCH: A runs {iterations} iterations, B's main group \"{name}\" {passes} passes"


def load_pairs(path, only):
    path = pathlib.Path(path).resolve()
    try:
        spec = json.load(open(path))
    except (OSError, json.JSONDecodeError) as error:
        fatal(f"cannot read pairs file {path}: {error}")
    pairs, seen_names, seen_ids = [], {}, {}
    for pair in spec["pairs"]:
        if only and pair["name"] not in only:
            continue
        entry = dict(pair)
        for side in ("a", "b"):
            file = pathlib.Path(pair[side])
            file = file if file.is_absolute() else path.parent / file
            if not file.exists():
                fatal(f"pair '{pair['name']}' {side.upper()} missing: {file}")
            try:
                scene = read_scene(file)
                name, ident = scene["name"], scene["id"]
            except (ValueError, KeyError, OSError) as error:
                fatal(f"pair '{pair['name']}' {side.upper()}: {file.name} is not a scene file ({error!r})")
            for value, seen, what in ((name, seen_names, "name"), (ident, seen_ids, "id")):
                if value in seen:
                    fatal(f"{file.name} and {seen[value]} share the scene {what} '{value}'; "
                          f"the harness finds scenes by name and the store keys them by id")
                seen[value] = file.name
            if any(word in name.lower() for word in ("stress test",)):
                fatal(f"{file.name}: this scene is never loaded by benchmarks")
            entry[side + "File"] = str(file)
            entry[side + "Scene"] = name
            entry[side + "Json"] = scene
            bubble = (scene.get("sceneState") or {}).get("safetyBubble") or {}
            entry.setdefault("bubble", {})[side.upper()] = bool(
                bubble.get("enabled", scene.get("safetyBubbleEnabled", False)))
        entry["sceneDifferences"] = non_geometry_differences(entry["aJson"], entry["bJson"])
        ok, text = pass_count_check(entry["aJson"], entry["bJson"])
        entry["passCount"] = {"ok": ok, "text": text}
        pairs.append(entry)
    if only and len(pairs) != len(only):
        missing = sorted(set(only) - {p["name"] for p in pairs})
        fatal(f"no such pair(s): {', '.join(missing)}")
    if not pairs:
        fatal("no pairs to run")
    return spec.get("defaults", {}), pairs


def launch_order(launch):
    return ["B", "A"] if launch % 2 else ["A", "B"]


def launch_plan(defaults, pair, launch):
    """One pair: the priming job, then two measured jobs. The second measured
    job compares its capture with the first's."""
    sides = launch_order(launch)
    jobs = [{"name": f"{pair['name']}/{PRIME}", "scene": pair[sides[1].lower() + "Scene"],
             **pair.get("job", {}), **PRIME_JOB}]
    for index, side in enumerate(sides):
        job = {"name": f"{pair['name']}/{side}", "scene": pair[side.lower() + "Scene"]}
        job.update(pair.get("job", {}))
        if index == 1:
            job["compareTo"] = f"{pair['name']}/{sides[0]}"
        jobs.append(job)
    return {"defaults": defaults, "jobs": jobs}


def run_launch(app, plan_path, store, out_json, png_dir, log_path, extra_env, timeout):
    """Start the app on one plan and wait for it, at most `timeout` seconds.
    Returns None, or what went wrong. The environment is the one
    perf_matrix.run_launch sets; that function has no time limit, so a hung app
    would hang the run."""
    binary = pathlib.Path(app) / "Contents" / "MacOS" / "Threshold"
    env = dict(os.environ)
    env.update({
        "THRESHOLD_BENCHMARK": "1",
        "THRESHOLD_BENCHMARK_PLAN": str(plan_path),
        "THRESHOLD_BENCHMARK_STORE_ROOT": str(store),
        "THRESHOLD_BENCHMARK_OUT": str(out_json),
        "THRESHOLD_BENCHMARK_PNG_DIR": str(png_dir),
    })
    env.update(extra_env)
    problem = None
    with open(log_path, "w") as log:
        proc = subprocess.Popen([str(binary)], env=env, stdout=subprocess.DEVNULL, stderr=log)
        try:
            code = proc.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()
            problem = f"launch timed out after {timeout:.0f} s and was stopped"
        else:
            if code != 0:
                problem = f"launch failed (exit {code})"
            elif not pathlib.Path(out_json).exists():
                problem = "launch wrote no result file"
    if problem:
        # In the log, so that `report` finds the reason again later.
        with open(log_path, "a") as log:
            log.write(f"\n[bench] FATAL (driver) {problem}\n")
    return problem


def git_state():
    """(short SHA, dirty) of the repository, read now. The app's own build stamp
    is not used: an unsigned local build carries none."""
    def git(*args):
        return subprocess.run(["git", "-C", str(REPO), *args], capture_output=True, text=True, timeout=30)
    try:
        sha = git("rev-parse", "--short", "HEAD")
        status = git("status", "--porcelain")
    except (OSError, subprocess.SubprocessError):
        return None, None
    if sha.returncode != 0 or status.returncode != 0:
        return None, None
    return sha.stdout.strip(), bool(status.stdout.strip())


def launch_files(out, launch, pair_name):
    stem = f"launch-{launch}-{pair_name}"
    return {"plan": out / f"plan-{launch}-{pair_name}.json", "json": out / f"{stem}.json",
            "log": out / f"{stem}.log", "png": out / f"png-{launch}"}


def check_launch(out, launch, pair_name, meta):
    """(problems, jobs by side). An empty problem list means the launch counts."""
    files = launch_files(out, launch, pair_name)
    sides = launch_order(launch)
    problems, jobs = [], {}
    defaults = meta.get("defaults") or {}
    pair = next((p for p in meta["pairs"] if p["name"] == pair_name), {})
    overrides = pair.get("job") or {}
    planned = {f"{pair_name}/{side}" for side in sides}
    if meta.get("prime"):
        planned.add(f"{pair_name}/{PRIME}")
    settings = {**defaults, **overrides}
    frames = int(settings.get("frames", 120))
    wants_literals = bool(settings.get("waitLiterals", False)) \
        and "parameterLiterals" not in (meta.get("env") or {}).get("THRESHOLD_BENCHMARK_FC_SKIP", "")

    data = None
    if not files["json"].exists():
        problems.append("no result file")
    else:
        try:
            data = json.load(open(files["json"]))
        except (OSError, json.JSONDecodeError) as error:
            problems.append(f"result file unreadable ({error})")
    if data is not None:
        by_name = {job.get("name"): job for job in data.get("jobs", [])}
        if data.get("buildConfiguration") != "Debug":
            problems.append(f"build is {data.get('buildConfiguration')}, not Debug: the private store is ignored there")
        for index, side in enumerate(sides):
            job = by_name.get(f"{pair_name}/{side}")
            if job is None:
                problems.append(f"job {side} did not run")
                continue
            jobs[side] = job
            measured = (job.get("metrics") or {}).get("frames")
            if measured != frames:
                problems.append(f"job {side} measured {measured} of {frames} frames")
            if wants_literals and job.get("literalFrames") != frames:
                problems.append(f"job {side}: parameter literals on {job.get('literalFrames')} of {frames} frames")
            if not (job.get("metrics") or {}).get("gpuMsMin", 0) > 0:
                problems.append(f"job {side} has no GPU time")
            if settings.get("png", False):
                png = files["png"] / f"{pair_name}_{side}.png"
                if not png.exists() or png.stat().st_size == 0:
                    problems.append(f"job {side}: capture {png.name} missing")
            if index == 1:
                diff = job.get("pixelDiff")
                if not diff:
                    problems.append("no picture comparison on the pair")
                elif diff.get("comparedTo") != f"{pair_name}/{sides[0]}":
                    problems.append(f"picture compared with '{diff.get('comparedTo')}', not the partner")
                elif "blocksOver16" not in diff or "shapeBlocks" not in diff:
                    problems.append("picture comparison has no shape-block figures: rebuild the Debug app")
                elif diff["shapeBlocks"] == 0:
                    problems.append("neither picture shows a shape: every block is background")
        if f"{pair_name}/{PRIME}" in planned and f"{pair_name}/{PRIME}" not in by_name:
            problems.append("the priming job did not run")
        extra = sorted(set(by_name) - planned)
        if extra:
            problems.append(f"unplanned job(s) in the result: {', '.join(map(str, extra))}")

    if not files["log"].exists():
        problems.append("no launch log")
    else:
        # The harness logs the bubble state each job ran with. It has to be the
        # one the scene file authors: a scene load does not switch a bubble off.
        current, ran_with = None, {}
        for line in open(files["log"], errors="replace"):
            started = re.search(r"\[bench\] job '([^']*)'", line)
            if started:
                current = started.group(1)
            state = re.search(r"\[bench\]\s+bubble enabled=(true|false)", line)
            if state and current:
                ran_with[current] = state.group(1) == "true"
        for side in sides:
            authored = (pair.get("bubble") or {}).get(side)
            actual = ran_with.get(f"{pair_name}/{side}")
            if authored is not None and actual is None:
                problems.append(f"the log does not say whether job {side} ran with the safety bubble")
            elif authored is not None and authored != actual:
                problems.append(f"job {side} ran with the safety bubble {'on' if actual else 'off'}; "
                                f"its scene file authors it {'on' if authored else 'off'}")
        for line in open(files["log"], errors="replace"):
            # Other subsystems write to the same stream; their WARN-like words
            # are not the harness's. The phrases are the harness's wherever they are.
            bench = "[bench]" in line
            if any(phrase in line for phrase in BAD_LOG_PHRASES) or (bench and any(w in line for w in BAD_LOG_WORDS)):
                text = line.split("[bench]", 1)[1].strip() if bench else line.strip()
                problems.append("log: " + (text if len(text) <= 160 else text[:157] + "..."))
    return problems, jobs


def cmd_run(args):
    app = pathlib.Path(args.app).resolve()
    only = [n.strip() for n in args.only.split(",") if n.strip()] if args.only else []
    defaults, pairs = load_pairs(args.pairs, only)
    if args.size:
        defaults = {**defaults, "size": args.size}
    for item in args.set:
        key, _, value = item.partition("=")
        try:
            defaults = {**defaults, key: json.loads(value)}
        except json.JSONDecodeError:
            fatal(f"--set wants KEY=JSON, e.g. shadows=false or frames=60, got '{item}'")
    if args.launches < 1:
        fatal("--launches must be at least 1")
    if args.launch_timeout <= 0:
        fatal("--launch-timeout must be above 0")
    if not (app / "Contents" / "MacOS" / "Threshold").exists():
        fatal(f"no executable in {app}")
    label = args.label or time.strftime("%Y-%m-%d-%H%M%S")
    out = pathlib.Path(args.out).resolve() if args.out else DEFAULT_RUNS / f"pairs-{label}"
    if out.exists() and any(out.iterdir()):
        fatal(f"{out} is not empty; pick another --label or --out")
    out.mkdir(parents=True, exist_ok=True)

    extra_env = {}
    for item in args.env:
        key, _, value = item.partition("=")
        extra_env[key] = value

    sha, dirty = git_state()
    plan = [{"launch": launch, "pair": pair["name"]}
            for launch in range(args.launches)
            # Walk the pairs backwards on odd launches so no pair always runs last.
            for pair in (reversed(pairs) if launch % 2 else pairs)]
    meta = {
        "app": str(app),
        "pairsFile": str(pathlib.Path(args.pairs).resolve()),
        "launches": args.launches,
        "plan": plan,
        "prime": True,
        "defaults": defaults,
        "env": extra_env,
        "git": {"sha": sha, "dirty": dirty},
        "started": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
        "pairs": [{k: v for k, v in pair.items() if not k.endswith("Json")} for pair in pairs],
    }
    # Written first, so a run that is interrupted still says what it planned.
    json.dump(meta, open(out / "run.json", "w"), indent=1, sort_keys=True)

    by_name = {pair["name"]: pair for pair in pairs}
    with tempfile.TemporaryDirectory(prefix="threshold-pairs-") as work:
        store = pathlib.Path(work) / "store"
        (store / "Scenes").mkdir(parents=True)
        for pair in pairs:
            for side in ("a", "b"):
                src = pathlib.Path(pair[side + "File"])
                shutil.copy(src, store / "Scenes" / f"{pair['name']}-{side}-{src.name}")
        if args.cooldown > 0:
            print(f"==> cooling down {args.cooldown}s", flush=True)
            time.sleep(args.cooldown)
        for index, step in enumerate(plan):
            launch, name = step["launch"], step["pair"]
            files = launch_files(out, launch, name)
            json.dump(launch_plan(defaults, by_name[name], launch), open(files["plan"], "w"), indent=1)
            started = time.time()
            # A failed or hung launch does not stop the run: the other pairs
            # can still be measured. Its reason is in its log, which
            # check_launch reads.
            run_launch(app, files["plan"], store, files["json"], files["png"], files["log"], extra_env,
                       args.launch_timeout)
            problems, _ = check_launch(out, launch, name, meta)
            state = "ok" if not problems else "FAILED: " + "; ".join(problems[:3])
            print(f"==> [{index + 1}/{len(plan)}] {name} launch {launch + 1}/{args.launches} "
                  f"({' then '.join(launch_order(launch))}) {time.time() - started:.0f}s {state}", flush=True)
            if args.gap > 0 and index + 1 < len(plan):
                time.sleep(args.gap)
    return report(out)


def shape_pct(diff, key):
    return 100.0 * diff[key] / max(diff["shapeBlocks"], 1)


def shape_words(diff):
    """Closeness word for one pixelDiff record: blocks off by more than 16, as
    a share of the blocks that are not background in at least one capture."""
    over = shape_pct(diff, "blocksOver16")
    if diff["differingPixels"] == 0:
        return "identical"
    if over <= SAME_SHAPE_PCT:
        return "same shape"
    if over <= CLOSE_SHAPE_PCT:
        return "close shape, visible differences"
    return "DIFFERENT shape"


def report(out):
    out = pathlib.Path(out).resolve()
    try:
        meta = json.load(open(out / "run.json"))
    except (OSError, json.JSONDecodeError) as error:
        fatal(f"no readable run.json in {out}: {error}")
    if "plan" not in meta:
        fatal(f"{out} was written by the earlier driver (several pairs per launch); "
              f"it cannot be checked launch by launch. Run the benchmark again.")
    launches = int(meta["launches"])
    # What must be there follows from launches x pairs. run.json's own plan is
    # the order the launches ran in, not the list of what counts.
    expected = [(launch, pair["name"]) for launch in range(launches) for pair in meta["pairs"]]

    median = perf_matrix.median
    spread = perf_matrix.spread_pct
    header = {}
    measured, failed = {}, {}
    for launch, name in expected:
        problems, jobs = check_launch(out, launch, name, meta)
        if problems:
            failed.setdefault(name, []).append((launch, problems))
            continue
        files = launch_files(out, launch, name)
        header = json.load(open(files["json"]))
        sides = launch_order(launch)
        sample = {"launch": launch, "order": "".join(sides), "diff": jobs[sides[1]]["pixelDiff"]}
        for side in ("A", "B"):
            m = jobs[side]["metrics"]
            png = files["png"] / f"{name}_{side}.png"
            sample[side] = {
                "min": m["gpuMsMin"], "avg": m["gpuMsAvg"], "p95": m["gpuMsP95"],
                "steps": round(m["iterationsAvg"], 3), "cpu": m.get("cpuEncodeMsAvg", 0.0),
                "size": f'{m["drawableWidth"]}x{m["drawableHeight"]}',
                "iterations": m.get("iters"), "raySteps": m.get("raySteps"),
                "capture": hashlib.sha256(png.read_bytes()).hexdigest() if png.exists() else None,
            }
        measured.setdefault(name, []).append(sample)

    git = meta.get("git") or {}
    if git.get("sha"):
        stamp = f"`{git['sha']}{'+dirty' if git.get('dirty') else ''}` (the repository when the run started"
        stamp += ", with uncommitted changes)" if git.get("dirty") else ", clean)"
    else:
        stamp = "commit not recorded (git was not available)"
    lines = [f"# Formula vs transform stack — {out.name}", "",
             f"- {stamp} · {header.get('deviceModel', '?')} · macOS {header.get('osVersion', '?')} · "
             f"{header.get('buildConfiguration', '?')} build · colour target {header.get('colorFormat', '?')}",
             f"- {launches} launches per pair. One launch times one pair and nothing else: A then B on even "
             "launches, B then A on odd ones."
             + (" Each launch first draws the second side's scene briefly (a priming job, not measured), so "
                "both measured jobs follow their partner's scene." if meta.get("prime") else ""),
             "- **A** = one condensed distance-estimator formula. **B** = primitive + transform stack.",
             "- Times are GPU ms per frame (command buffer start to end) of the native raymarch pass. A launch's "
             "figure is its fastest frame. `A med` / `B med` are the median of that over the launches, "
             "`A best` / `B best` the fastest frame of any launch.",
             "- **B/A** is `B med` / `A med`: what the transform form costs relative to the formula. `per launch` "
             "is the lowest and highest B/A inside single launches; `B/A best` is on `best`. `spread` is the "
             "range of a side's launch figures as a share of their median.",
             "- Steps are march steps per ray that hit, median over launches.",
             f"- Shape: A's capture against B's from the same launch, after averaging each over "
             f"8x8-pixel blocks. The figure is the blocks off by more than 16/255 in a channel as a share of the "
             f"shape blocks, those that are not background in at least one capture (background = within 4/255 of a "
             f"corner block of the same capture); the empty part of the frame is not in the denominator. "
             f"\"same shape\" = at most {SAME_SHAPE_PCT:g}%, \"close shape, visible differences\" = at most "
             f"{CLOSE_SHAPE_PCT:g}%, otherwise DIFFERENT. Worst launch shown. Per-pixel figures are in Picture detail; they mostly count "
             f"sub-pixel texture.",
             "- No pair is like for like in the renderer: it treats a formula and a warped primitive "
             "differently in ways listed under Renderer differences. Read each ratio with its list.",
             ]
    shown = {k: v for k, v in (meta.get("defaults") or {}).items() if k not in ("png", "waitLiterals")}
    lines.append(f"- job settings for every pair: `{json.dumps(shown, sort_keys=True)}`. Settings of single pairs "
                 "are listed under Pairs; they win over these, key by key inside `qc`.")
    lines.append("- The safety bubble is pinned per pair to what its scene files author, because loading a scene "
                 "does not switch off a bubble the app already has, and the app starts with one. Each launch is "
                 "checked for it. The rest comes from the scene files as the app applies them on load, and from "
                 "the renderer's own per-type tuning (Renderer differences).")
    if meta.get("env"):
        lines.append(f"- extra env: `{json.dumps(meta['env'], sort_keys=True)}`")

    summary = {"run": out.name, "launches": launches, "git": git, "pairs": [], "failed": {}}
    notes, detail, unmeasured = [], [], []
    groups = []
    for pair in meta["pairs"]:
        path = pair.get("path", DEFAULT_PATH)
        if path not in groups:
            groups.append(path)
    for group in groups:
        lines += ["", f"## {group[0].upper() + group[1:]}", "",
                  "| pair | A med | B med | B/A | per launch | A best | B best | B/A best | spread A / B | "
                  "steps A | steps B | shape | verdict |",
                  "|---|---|---|---|---|---|---|---|---|---|---|---|---|"]
        for pair in meta["pairs"]:
            if pair.get("path", DEFAULT_PATH) != group:
                continue
            name = pair["name"]
            samples = measured.get(name, [])
            if name in failed or len(samples) != launches:
                count = len(failed.get(name, []))
                lines.append(f"| {name} | — | — | — | — | — | — | — | — | — | — | — | "
                             f"NOT MEASURED: {count} of {launches} launches failed their checks (see Failed launches) |")
                summary["pairs"].append({"name": name, "path": group, "verdict": "not measured"})
                unmeasured.append(name)
                continue
            a = {k: [s["A"][k] for s in samples] for k in ("min", "avg", "p95", "steps", "cpu")}
            b = {k: [s["B"][k] for s in samples] for k in ("min", "avg", "p95", "steps", "cpu")}
            ratio = median(b["min"]) / median(a["min"]) if median(a["min"]) > 0 else 0.0
            ratio_best = min(b["min"]) / min(a["min"]) if min(a["min"]) > 0 else 0.0
            per_launch = [s["B"]["min"] / s["A"]["min"] for s in samples if s["A"]["min"] > 0]
            # Slower or faster only when every launch of one side beats every
            # launch of the other, however small the gap.
            _, separated = perf_matrix.verdict(a["min"], b["min"], 0.0)
            if separated == "SLOWER":
                speed = f"transforms {ratio:.2f}x slower"
            elif separated == "FASTER":
                speed = f"transforms {1 / ratio:.2f}x faster" if ratio > 0 else "transforms faster"
            else:
                speed = f"not separated: launches overlap (medians say {ratio:.2f}x)"
            if separated != "same" and abs(ratio - 1.0) < 0.02:
                speed += " (under 2%: parity for practical purposes)"

            # The capture can depend on which side ran first; show the worst launch.
            diffs = sorted((s["diff"] for s in samples),
                           key=lambda d: (shape_pct(d, "blocksOver16"), d["meanBlockDelta"]))
            diff = diffs[-1]
            closeness = shape_words(diff)
            blocks, pixels = max(diff["blocks"], 1), max(diff["pixels"], 1)
            coverage = 100.0 * diff["shapeBlocks"] / blocks
            shape = (f"{shape_pct(diff, 'blocksOver16'):.2f}% of shape blocks off by >16 · "
                     f"shape covers {coverage:.1f}% of the frame · mean {diff['meanBlockDelta']:.2f}")

            # What the launches themselves show about the comparison, and no
            # more: equal everywhere, equal inside each order, or neither.
            def distinct(order=None):
                return len({json.dumps({k: s["diff"][k] for k in s["diff"] if k != "comparedTo"}, sort_keys=True)
                            for s in samples if order in (None, s["order"])})
            counts = {order: sum(1 for s in samples if s["order"] == order) for order in ("AB", "BA")}
            if distinct() == 1:
                between = f"same in all {len(samples)} launches"
            elif distinct("AB") <= 1 and distinct("BA") <= 1:
                between = (f"same within each order ({counts['AB']} A-first, {counts['BA']} B-first launches), "
                           f"differs between the two orders")
            else:
                between = "differs between launches of the same order"
            detail.append(
                f"| {name} | {coverage:.1f}% | {shape_pct(diff, 'blocksOver16'):.2f}% | "
                f"{shape_pct(diff, 'blocksOver8'):.2f}% | {100.0 * diff['blocksOver16'] / blocks:.2f}% | "
                f"{diff['meanBlockDelta']:.2f} | {diff['maxBlockDelta']:.1f} | "
                f"{100.0 * diff['pixelsOver16'] / pixels:.2f}% | {100.0 * diff['differingPixels'] / pixels:.1f}% | "
                f"{diff['meanAbsDelta']:.2f} | {diff['maxChannelDelta']} | {between} |")

            declared = pair.get("equivalent", True)
            verdict = speed + "; " + closeness
            if not declared:
                verdict = f"NOT EQUIVALENT ({pair.get('reason', 'no reason given')}); " + verdict
            if closeness == "DIFFERENT shape":
                verdict += ": the two sides do not draw the same thing, the ratio compares different work"
            caveats = pair.get("caveats") or []
            if caveats:
                verdict += f"; {len(caveats)} renderer difference{'s' if len(caveats) != 1 else ''}"

            lines.append(
                f"| {name} | {median(a['min']):.2f} | {median(b['min']):.2f} | **{ratio:.2f}** | "
                f"{min(per_launch):.2f}–{max(per_launch):.2f} | {min(a['min']):.2f} | {min(b['min']):.2f} | "
                f"{ratio_best:.2f} | {spread(a['min']):.1f}% / {spread(b['min']):.1f}% | "
                f"{median(a['steps']):.2f} | {median(b['steps']):.2f} | {shape} | {verdict} |")

            for side, row in (("A", a), ("B", b)):
                # Thousandths move with frame averaging; more than that is a different march.
                if max(row["steps"]) - min(row["steps"]) > 0.005 * max(median(row["steps"]), 1e-9):
                    orders = ", ".join(f"{s[side]['steps']:.2f} ({s['order']})" for s in samples)
                    notes.append(f"- {name}/{side}: step count differs between launches: {orders}. "
                                 f"The launches did not march the same way.")
                by_order = {order: {s[side]["capture"] for s in samples if s["order"] == order}
                            for order in ("AB", "BA")}
                unstable = False
                for order, shots in by_order.items():
                    if len(shots) > 1:
                        unstable = True
                        count = sum(1 for s in samples if s["order"] == order)
                        notes.append(f"- {name}/{side}: {len(shots)} different captures over the {count} "
                                     f"{order[0]}-first launches: the capture is not reproducible")
                if not unstable and by_order["AB"] and by_order["BA"] and by_order["AB"] != by_order["BA"]:
                    notes.append(f"- {name}/{side}: the capture of A-first launches differs from that of "
                                 f"B-first launches (each is the same in all its launches)")
                if spread(row["min"]) > 10.0:
                    notes.append(f"- {name}/{side}: fastest frame moved {spread(row['min']):.0f}% between launches "
                                 f"({', '.join(f'{v:.2f}' for v in row['min'])} ms)")
                noisy = [f"{s[side]['cpu']:.2f} ms in launch {s['launch']}" for s in samples
                         if s[side]["cpu"] > NOISY_CPU_ENCODE_MS]
                if noisy:
                    notes.append(f"- {name}/{side}: CPU encode time above {NOISY_CPU_ENCODE_MS} ms "
                                 f"({', '.join(noisy)}): those launches were not quiet")
                excess = [100.0 * (s[side]["avg"] / s[side]["min"] - 1.0) for s in samples if s[side]["min"] > 0]
                if excess and max(excess) > NOISY_AVG_OVER_MIN_PCT:
                    notes.append(f"- {name}/{side}: the average frame is {min(excess):.0f} to {max(excess):.0f}% above "
                                 f"the fastest (over {NOISY_AVG_OVER_MIN_PCT:.0f}%): the machine or "
                                 f"the build, not told apart. A side with frames of 15 ms or more then reads high")
            sa, sb = samples[0]["A"], samples[0]["B"]
            if (sa["iterations"], sa["raySteps"]) != (sb["iterations"], sb["raySteps"]):
                notes.append(f"- {name}: quality in effect differs, A iterations/ray steps "
                             f"{sa['iterations']}/{sa['raySteps']}, B {sb['iterations']}/{sb['raySteps']}")
            if pair.get("sceneDifferences"):
                notes.append(f"- {name}: the two scene files differ outside the geometry in "
                             f"{', '.join('`' + k + '`' for k in pair['sceneDifferences'][:12])}"
                             + (" …" if len(pair["sceneDifferences"]) > 12 else ""))
            summary["pairs"].append({
                "name": name, "path": group, "note": pair.get("note"), "size": sa["size"],
                "ratio": ratio, "ratioBest": ratio_best, "ratioPerLaunch": per_launch,
                "speed": speed, "verdict": verdict, "shape": closeness, "pixelDiff": diff,
                "caveats": caveats,
                "shapePct": shape_pct(diff, "blocksOver16"), "shapeCoverPct": coverage,
                "orders": [s["order"] for s in samples],
                "captures": {side: [s[side]["capture"] for s in samples] for side in ("A", "B")},
                "a": a, "b": b,
            })

    if detail:
        lines += ["", "## Picture detail", "",
                  "Worst launch of each pair. Block figures are on 8x8-pixel means; pixel figures are raw. "
                  "\"Shape covers\" is the share of the frame's blocks that are not background in at least one capture; "
                  "the two \"shape blocks\" columns divide by those, \"of frame\" by every block. Mean block and "
                  "pixel deltas are over the whole frame. \"Comparison between launches\" says whether these "
                  "figures were the same in every launch of this run.", "",
                  "| pair | shape covers | shape blocks off by >16 | shape blocks off by >8 | of frame off by >16 | "
                  "mean block delta | max block delta | pixels off by >16 | pixels that differ | mean pixel delta | "
                  "max pixel delta | comparison between launches |",
                  "|---|---|---|---|---|---|---|---|---|---|---|---|"] + detail

    lines += ["", "## Pairs", ""]
    for pair in meta["pairs"]:
        own = f" Job settings `{json.dumps(pair['job'], sort_keys=True)}`." if pair.get("job") else ""
        lines.append(f"- **{pair['name']}**: {pair.get('note', '')} "
                     f"A `{pathlib.Path(pair['aFile']).name}`, B `{pathlib.Path(pair['bFile']).name}`.{own}")

    lines += ["", "## Renderer differences", "",
              "What the renderer does differently for the two sides of a pair, beyond evaluating a formula or "
              "walking a stack. Each is part of the ratio above.", ""]
    for pair in meta["pairs"]:
        caveats = pair.get("caveats") or []
        lines.append(f"- **{pair['name']}**" + (":" if caveats else ": none recorded in the pairs file"))
        lines += [f"  - {text}" for text in caveats]

    lines += ["", "## Checks", ""]
    for pair in meta["pairs"]:
        check = pair.get("passCount") or {}
        lines.append(f"- {pair['name']}: {check.get('text', 'pass counts not checked')}")
    lines += notes or ["- step counts, captures and fastest frames agree between launches; CPU encode time stayed "
                       "low; quality and non-geometry scene fields agree within every pair"]
    if notes and not any("capture" in note for note in notes) and summary["pairs"] and not unmeasured:
        lines.append(f"- captures: each side's capture is byte-identical in all {launches} launches of its pair, "
                     f"whichever side ran first")

    if failed:
        lines += ["", "## Failed launches", "",
                  "A pair with a failed launch gets no figures. Fix the cause and run it again.", ""]
        for name, items in failed.items():
            for launch, problems in items:
                lines.append(f"- {name}, launch {launch} ({' then '.join(launch_order(launch))}): " + "; ".join(problems))
            summary["failed"][name] = [{"launch": launch, "problems": problems} for launch, problems in items]
    summary["checks"] = notes
    lines += ["", f"Captures: `png-<launch>/<pair>_A.png` and `<pair>_B.png` in `{out}`."]

    text = "\n".join(lines) + "\n"
    (out / "REPORT.md").write_text(text)
    json.dump(summary, open(out / "summary.json", "w"), indent=1, sort_keys=True)
    print(text)
    if failed:
        count = sum(len(items) for items in failed.values())
        print(f"FAILED: {count} launch(es) did not pass their checks ({', '.join(failed)})", file=sys.stderr)
    if unmeasured:
        print(f"FAILED: not measured: {', '.join(unmeasured)}", file=sys.stderr)
    return 2 if failed or unmeasured else 0


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    run = sub.add_parser("run")
    run.add_argument("--app", default=str(DEFAULT_APP), help="Debug Threshold.app (default: .build/DerivedData)")
    run.add_argument("--pairs", default=str(DEFAULT_PAIRS))
    run.add_argument("--launches", type=int, default=5, help="launches per pair (default 5)")
    run.add_argument("--label", help="run directory becomes Baselines/perf-matrix/runs/pairs-<label>")
    run.add_argument("--out", help="run directory, instead of --label")
    run.add_argument("--only", help="comma-separated pair names")
    run.add_argument("--size", help="WxH, overriding the pairs file")
    run.add_argument("--set", action="append", default=[],
                     help="job field for every job as KEY=JSON, e.g. shadows=false (primary march alone)")
    run.add_argument("--cooldown", type=int, default=0, help="seconds to wait before the first launch")
    run.add_argument("--gap", type=float, default=2.0, help="seconds between launches")
    run.add_argument("--launch-timeout", type=float, default=300.0,
                     help="seconds before a launch is stopped and counted as failed (default 300)")
    run.add_argument("--env", action="append", default=[], help="extra KEY=VALUE for every launch")
    rep = sub.add_parser("report")
    rep.add_argument("dir")
    args = parser.parse_args()
    sys.exit(cmd_run(args) if args.command == "run" else report(args.dir))


if __name__ == "__main__":
    main()
