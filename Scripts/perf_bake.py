#!/usr/bin/env python3
"""Which baked parameters pay for their compile?

    Scripts/perf_bake.py run --app X.app --out DIR [--scenes A,B] [--arms full,none] [--rounds 4]
    Scripts/perf_bake.py report DIR

One launch times every arm (a set of uniform words allowed to become literals)
of every scene, in interleaved rounds (Threshold/Analytics/MacBakeBenchmark.swift).
Needs a build with DEBUG or THRESHOLD_TESTING, so scenes load from a private store.
Results land in DIR after each scene; `run` again with the same DIR resumes.
Compile times are cold only the first time a machine builds a pipeline.
"""
import argparse, collections, gzip, json, os, pathlib, random, shutil, statistics, subprocess, sys, tempfile

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
from shader_parameter_layout import ROOT, switch_words, uniform_layout  # noqa: E402

GROUPS = {
    "formula": "minDistance fractalScale fractalIterations foldingLimit sphereRadius fractalType "
               "sphericalInversionMode sphericalInversionRadius sphereProjectionBlend sphereProjectionRadius "
               "formulaParams precomputedFractal",
    "warp": "spaceWarpStrength spaceWarpParam1 spaceWarpParam2 spaceWarpParam3 spaceWarpAxis spaceWarpStack",
    "objects": "sceneFields",
    "march": "maxRaySteps maxViewDistance marchEpsilonScale stepMultiplier smartAdvanceEnabled coneMarchScale "
             "benchCollectSteps benchAblate",
    "bounds": "safetyBubbleRadius safetyBubbleEnabled safetyBubbleShape safetyBubbleFadeEnabled "
              "safetyBubbleFadeWidth safetyBubbleStrength handField boundingSphereRadius floorCenterRadius "
              "passthroughBackground boundingFogEnabled boundingShadowDepth boundingShapeType boundToSpaceMode "
              "boundSpaceSize boundAmbientStrength boundingShapeCenter",
    "color": "colorMix colorIterations colorScheme",
    "light": "glowIntensity lightingSoftness shadowsEnabled precomputedLighting precomputedFog atmosphereEffect foldSeams",
    "surface": "surfaceEffect",
}
GEOMETRY = ["formula", "warp", "objects", "march", "bounds"]
LOOK = ["color", "light", "surface"]


def make_arms():
    group_of = {name: group for group, names in GROUPS.items() for name in names.split()}
    words, switches, dragged = collections.defaultdict(set), set(), set()
    for field in uniform_layout().children:
        for leaf in field.scalars():
            if leaf.padding or leaf.always_live:
                continue
            words[group_of[field.name]].add(leaf.word_index)  # KeyError: a new field needs a group
            if leaf.metal_type in ("int", "uint"):
                switches.add(leaf.word_index)
            if leaf.path in ("fractalIterations", "maxRaySteps"):
                dragged.add(leaf.word_index)
    # What the app's first compile bakes (FirstCompileSwitches).
    toggles = set(switch_words(uniform_layout()))
    every = set().union(*words.values())
    geometry = set().union(*(words[g] for g in GEOMETRY))
    arms = [("none", set(), set()), ("full", every, set()), ("full-again", every, set()),
            ("geometry", geometry, set()), ("look", every - geometry, set()),
            ("switches", switches, set()), ("switches+neutral", switches, every),
            ("geometry+switches", geometry | switches, set()),
            ("geometry+switches+neutral", geometry | switches, every)]
    arms += [(f"only-{g}", words[g], set()) for g in GROUPS]
    arms += [(f"no-{g}", every - words[g], set()) for g in GROUPS]
    arms += [("toggles", toggles, set()), ("toggles+neutral", toggles, every),
             ("toggles+iterations", toggles | dragged, set())]
    arms += [(f"toggles+{g}", toggles | words[g], set()) for g in ("bounds", "formula", "warp")]
    arms += [("toggles-warp", toggles - words["warp"], set())]
    return [{"name": n, "words": sorted(w), "neutralWords": sorted(z)} for n, w, z in arms]


def scene_name(path):
    raw = path.read_bytes()
    return json.loads(gzip.decompress(raw) if raw[:2] == b"\x1f\x8b" else raw)["name"]


def gpu_busy():
    text = subprocess.run(["ioreg", "-r", "-d", "1", "-w", "0", "-c", "IOAccelerator"], capture_output=True, text=True).stdout
    return max([int(p.split(",")[0].split("}")[0]) for p in text.split('"Device Utilization %"=')[1:]] or [0])


def load(out):
    scenes = {}
    for path in sorted(out.glob("part-*.json")):
        for scene in json.load(open(path))["scenes"]:
            scenes[scene["scene"]] = scene
    return scenes


def run(args):
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    busy = statistics.median(gpu_busy() for _ in range(5))
    if busy > 25 and not args.allow_busy:
        sys.exit(f"FATAL: the GPU is {busy}% busy before the run; close what is drawing (or --allow-busy)")
    files = {}
    for path in sorted((ROOT / "Threshold/Examples").rglob("*.thresh")):
        files.setdefault(scene_name(path), path)
    wanted = args.scenes.split(",") if args.scenes else list(files)
    missing = [s for s in wanted if s not in files]
    if missing:
        sys.exit(f"FATAL: no bundled scene named {missing}; have {sorted(files)}")
    done = load(out)
    todo = [s for s in wanted if s not in done]
    arms = make_arms()
    if args.arms:
        arms = [a for a in arms if a["name"] in args.arms.split(",")]
    part = len(list(out.glob("part-*.json")))
    with tempfile.TemporaryDirectory(prefix="threshold-bake-") as work:
        store = pathlib.Path(work) / "store"
        (store / "Scenes").mkdir(parents=True)
        for name in todo:
            shutil.copy(files[name], store / "Scenes" / files[name].name)
        width, height = map(int, args.size.split("x"))
        plan = pathlib.Path(work) / "plan.json"
        plan.write_text(json.dumps({
            "out": str(out / f"part-{part}.json"), "scenes": todo, "arms": arms, "width": width, "height": height,
            "rounds": args.rounds, "frames": args.frames, "discard": args.discard, "orbitDeg": args.orbit}))
        env = dict(os.environ, THRESHOLD_BENCHMARK="1", THRESHOLD_BENCHMARK_FORMAT="f16",
                   THRESHOLD_BENCHMARK_BAKE_PLAN=str(plan), THRESHOLD_BENCHMARK_STORE_ROOT=str(store))
        with open(out / f"part-{part}.log", "w") as log:
            code = subprocess.run([str(args.app / "Contents/MacOS/Threshold")], env=env,
                                  stdout=subprocess.DEVNULL, stderr=log).returncode
    print(f"exit {code}, {len(load(out))} scene(s) in {out}")
    return code or report(args)


def ratios(scene, name, base):
    """Per-round median of an arm over the base arm's median of the same round."""
    arms = {a["name"]: a for a in scene["arms"]}
    if name not in arms or base not in arms:
        return []
    return [statistics.median(a) / statistics.median(b)
            for a, b in zip(arms[name]["rounds"], arms[base]["rounds"]) if a and b]


def geomean(values):
    return statistics.geometric_mean(values) if values else float("nan")


def interval(values, rng):
    """95% bootstrap interval of the geometric mean over scenes."""
    if len(values) < 3:
        return float("nan"), float("nan")
    draws = sorted(geomean(rng.choices(values, k=len(values))) for _ in range(2000))
    return draws[50], draws[1949]


def report(args):
    scenes = load(args.out.resolve())
    rng = random.Random(1)
    names = list(dict.fromkeys(a["name"] for s in scenes.values() for a in s["arms"]))
    bad = [(s["scene"], a["name"], a.get("error"), a["wrongFrames"], a["rebuilds"])
           for s in scenes.values() for a in s["arms"] if a.get("error") or a["wrongFrames"] or a["rebuilds"]]
    print(f"{len(scenes)} scenes. Frame time against 'none' (the structural pipeline); below 1 is faster.\n")
    print(f"{'arm':<28}{'geomean':>8}  {'95% interval':<15}{'>5% faster':>11}{'>5% slower':>11}{'build ms':>10}")
    for name in names:
        r = [statistics.median(v) for s in scenes.values() if (v := ratios(s, name, "none"))]
        lo, hi = interval(r, rng)
        built = [a["functionMs"] + a["pipelineMs"] for s in scenes.values() for a in s["arms"]
                 if a["name"] == name and a.get("pipelineMs") is not None]
        print(f"{name:<28}{geomean(r):8.3f}  {lo:.3f}-{hi:.3f}    {sum(v < .95 for v in r):>10}{sum(v > 1.05 for v in r):>11}"
              f"{statistics.median(built) if built else float('nan'):10.0f}")
    noise = [abs(statistics.median(v) - 1) * 100 for s in scenes.values() if (v := ratios(s, "full-again", "full"))]
    if noise:
        print(f"\nNoise (full against itself): median {statistics.median(noise):.1f}%, worst {max(noise):.1f}%")
    if args.detail:
        for s in scenes.values():
            print(f"\n{s['scene']} (type {s['fractalType']}, custom {s['customShader']})")
            for a in s["arms"]:
                v = ratios(s, a["name"], "none")
                if v:
                    ms = statistics.median(x for r in a["rounds"] for x in r)
                    print(f"  {a['name']:<28}{ms:8.2f} ms {statistics.median(v):7.3f}  {a['bakedWords']:>4} words"
                          f"  build {(a.get('functionMs') or 0):6.0f} + {(a.get('pipelineMs') or 0):6.0f} ms")
    if bad:
        print("\nNot clean (scene, arm, error, frames off the arm's pipeline, rebuilds while timing):")
        for row in bad:
            print("  ", row)
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    r = sub.add_parser("run"); r.set_defaults(func=run)
    r.add_argument("--app", type=pathlib.Path, default=ROOT / ".build/BakeBench/Build/Products/Release/Threshold.app")
    r.add_argument("--out", type=pathlib.Path, required=True)
    r.add_argument("--scenes"); r.add_argument("--arms")
    r.add_argument("--size", default="1920x1080")
    r.add_argument("--rounds", type=int, default=4); r.add_argument("--frames", type=int, default=8)
    r.add_argument("--discard", type=int, default=4); r.add_argument("--orbit", type=float, default=0.1)
    r.add_argument("--allow-busy", action="store_true")
    p = sub.add_parser("report"); p.set_defaults(func=report)
    p.add_argument("out", type=pathlib.Path)
    for each in (r, p):
        each.add_argument("--detail", action="store_true")
    args = parser.parse_args()
    sys.exit(args.func(args))


if __name__ == "__main__":
    main()
