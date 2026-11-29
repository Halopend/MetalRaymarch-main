#!/usr/bin/env bash
# Mac perf regression gate for the raymarch renderer.
#
# Runs the headless benchmark harness (THRESHOLD_BENCHMARK=1, hermetic — it
# ignores and never touches the user's persisted settings) on the canonical
# "Twilight Mandelbox" scene at 1080p in three configs:
#
#   accel-on        the acceleration levers a real install runs with (cone
#                   march, distance LOD, over-relaxation, bounding-sphere skip),
#                   every ray started at the camera
#   accel-off       raw march at code defaults, every ray started at the camera;
#                   exercises the unaccelerated path the levers hide
#   accel-on-guide  accel-on with the frame-to-frame march guide reading (the
#                   shipped behaviour for a still scene)
#
# The first two pin THRESHOLD_BENCHMARK_MARCH_GUIDE=0 so they keep measuring the
# march itself; otherwise the guide would hide a regression in it.
#
# The gate deliberately does NOT run the "Stress test" scene (owner's rule);
# only the Twilight Mandelbox scene file is staged into the benchmark store.
# (Retargeted from "Bulatov Limit Set", which left the catalog: numbers from
# before the retarget are not comparable.)
#
# It fails if a config's GPU time regresses more than TOLERANCE_PCT vs the
# checked-in baseline, if the measured steps-to-converge drift (behavior
# change), or if the captured PNG is not byte-identical to the baseline PNG
# (visual change — captures are phase-deterministic and always start cold, so
# identical is the expectation, not a stretch goal; accel-on-guide must
# reproduce the accel-on image).
#
# GPU time is gpuMsAvg for the cold configs and gpuMsMin (fastest frame) for
# accel-on-guide: its frames are short enough that GPU clock scaling moves the
# average by 20-40% between launches while the fastest frame holds within 2%.
#
# Usage:
#   Scripts/perf-gate.sh               # build + gate
#   PERF_GATE_SKIP_BUILD=1 Scripts/perf-gate.sh
#   Scripts/perf-gate.sh --rebaseline  # accept current numbers as the new baseline
#
# Exit: 0 = pass, 1 = regression, 2 = harness/infra failure.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO"

TOLERANCE_PCT="${PERF_GATE_TOLERANCE_PCT:-5}"
STEPS_TOLERANCE_PCT="${PERF_GATE_STEPS_TOLERANCE_PCT:-2}"
SCENE="Twilight Mandelbox"
SCENE_FILE="Mandelbox_Twillight.thresh"
BASELINE_PREFIX="mac-twilight-mandelbox-1080p"
SIZE="1920x1080"
ACCEL_QC="coneMarchStrength=1,distanceLODStrength=0.98,overRelaxationMax=1.6,boundingSphereSkipEnabled=1"
BASE="$REPO/Baselines"
REBASELINE=0
[[ "${1:-}" == "--rebaseline" ]] && REBASELINE=1

if [[ "${PERF_GATE_SKIP_BUILD:-0}" != "1" ]]; then
    echo "==> building ThresholdMac"
    Scripts/build.sh mac >/dev/null
fi

# build.sh builds into the repo-local DerivedData (.build/DerivedData, or
# THRESHOLD_DERIVED_DATA_PATH). Prefer that; fall back to Xcode's global
# DerivedData resolved by WorkspacePath — "newest Threshold-*" is wrong
# whenever a worktree/second checkout has built more recently.
APP="${THRESHOLD_DERIVED_DATA_PATH:-$REPO/.build/DerivedData}/Build/Products/Debug/Threshold.app"
if [[ ! -x "$APP/Contents/MacOS/Threshold" ]]; then
    APP=""
    for dd in "$HOME"/Library/Developer/Xcode/DerivedData/Threshold-*; do
        wp="$(defaults read "$dd/info" WorkspacePath 2>/dev/null || true)"
        if [[ "$wp" == "$REPO/Threshold.xcodeproj" ]]; then
            APP="$dd/Build/Products/Debug/Threshold.app"
            break
        fi
    done
fi
[[ -n "$APP" && -x "$APP/Contents/MacOS/Threshold" ]] \
    || { echo "FATAL: no built Threshold.app for $REPO (run without PERF_GATE_SKIP_BUILD)" >&2; exit 2; }
echo "==> app: $APP"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# Hermetic preset store: the user's live store may be iCloud-mode, which an
# unsigned debug build cannot resolve. Stage the canonical scene (a bundled
# example scene) into a temp store root and point the app there via
# THRESHOLD_BENCHMARK_STORE_ROOT.
SCENE_SRC="$REPO/Threshold/Examples/Scenes/$SCENE_FILE"
[[ -f "$SCENE_SRC" ]] || { echo "FATAL: canonical scene file missing: $SCENE_SRC" >&2; exit 2; }
mkdir -p "$WORK/store/Scenes"
cp "$SCENE_SRC" "$WORK/store/Scenes/"

run_config() { # $1=name  $2=qc-override ("" for none)  $3=march guide ("0" = never read, "" = normal)
    local name="$1" qc="$2" guide="$3"
    mkdir -p "$WORK/png-$name"
    echo "==> running $name"
    env THRESHOLD_BENCHMARK=1 \
        THRESHOLD_BENCHMARK_STORE_ROOT="$WORK/store" \
        THRESHOLD_BENCHMARK_SCENES="$SCENE" \
        THRESHOLD_BENCHMARK_SHADOWS=1 \
        THRESHOLD_BENCHMARK_SIZE="$SIZE" \
        ${qc:+THRESHOLD_BENCHMARK_QC="$qc"} \
        ${guide:+THRESHOLD_BENCHMARK_MARCH_GUIDE="$guide"} \
        THRESHOLD_BENCHMARK_OUT="$WORK/$name.json" \
        THRESHOLD_BENCHMARK_PNG_DIR="$WORK/png-$name" \
        "$APP/Contents/MacOS/Threshold" >"$WORK/$name.log" 2>&1 || true
    grep "🏁" "$WORK/$name.log" | sed 's/^/    /' || true
    # A missing scene used to be a WARN that still produced (empty) output.
    if grep -q "WARN scene not found" "$WORK/$name.log"; then
        echo "FATAL: $name: scene '$SCENE' not found in the benchmark store" >&2; exit 2
    fi
    [[ -f "$WORK/$name.json" ]] || { echo "FATAL: $name produced no JSON" >&2; exit 2; }
    [[ -f "$WORK/png-$name/$SCENE.png" ]] || { echo "FATAL: $name produced no PNG" >&2; exit 2; }
}

run_config accel-on       "$ACCEL_QC" 0
run_config accel-off      ""          0
run_config accel-on-guide "$ACCEL_QC" ""

if [[ "$REBASELINE" == "1" ]]; then
    # Refuse to reset the timing baselines from a degenerate run (zero
    # GPU/step samples would re-baseline the gate on instrumentation loss).
    python3 - "$WORK" <<'EOF' || { echo "FATAL: refusing to rebaseline an invalid run" >&2; exit 2; }
import json, sys, pathlib
work = pathlib.Path(sys.argv[1])
bad = []
for name in ("accel-on", "accel-off", "accel-on-guide"):
    rec = json.load(open(work / f"{name}.json"))["scenes"][0]
    zero = [k for k in ("gpuMsAvg", "iterationsAvg") if float(rec.get(k) or 0) <= 0.0]
    if not int(rec.get("frames") or 0) > 0:
        zero.append("frames")
    if zero:
        bad.append(f"{name}: zero {', '.join(zero)}")
if bad:
    print("; ".join(bad), file=sys.stderr)
    sys.exit(1)
EOF
    mkdir -p "$BASE/png-accel-on" "$BASE/png-accel-off"
    cp "$WORK/accel-on.json"  "$BASE/$BASELINE_PREFIX-accel-on.json"
    cp "$WORK/accel-off.json" "$BASE/$BASELINE_PREFIX-accel-off.json"
    cp "$WORK/accel-on-guide.json" "$BASE/$BASELINE_PREFIX-accel-on-guide.json"
    cp "$WORK/png-accel-on/$SCENE.png"  "$BASE/png-accel-on/"
    cp "$WORK/png-accel-off/$SCENE.png" "$BASE/png-accel-off/"
    echo "==> REBASELINED. Review + commit the Baselines/ changes."
    exit 0
fi

rc=0
python3 - "$WORK" "$BASE" "$TOLERANCE_PCT" "$STEPS_TOLERANCE_PCT" "$SCENE" "$BASELINE_PREFIX" <<'EOF' || rc=$?
import json, sys, pathlib
work, base, tol, steps_tol, scene, prefix = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), float(sys.argv[3]), float(sys.argv[4]), sys.argv[5], sys.argv[6]
fail = False

def instrumentation_loss(record):
    # Zero samples = harness instrumentation loss (gpuMsAvg 0 when no GPU
    # samples), which previously read as a −100% "improved" green pass.
    zero = [k for k in ("gpuMsAvg", "iterationsAvg") if float(record.get(k) or 0) <= 0.0]
    if not int(record.get("frames") or 0) > 0:
        zero.append("frames")
    return zero

# name -> (GPU metric, directory of the PNG it must reproduce)
configs = {
    "accel-on": ("gpuMsAvg", "png-accel-on"),
    "accel-off": ("gpuMsAvg", "png-accel-off"),
    "accel-on-guide": ("gpuMsMin", "png-accel-on"),
}
for name, (metric, png_dir) in configs.items():
    cur = json.load(open(work / f"{name}.json"))["scenes"][0]
    ref_path = base / f"{prefix}-{name}.json"
    if not ref_path.exists():
        print(f"{name}: NO BASELINE ({ref_path.name}); run with --rebaseline.")
        fail = True
        continue
    ref = json.load(open(ref_path))["scenes"][0]
    loss = instrumentation_loss(cur)
    if loss:
        print(f"{name}: INSTRUMENTATION LOSS — zero {', '.join(loss)}; failing the gate instead of reading it as an improvement.")
        fail = True
        continue
    ref_loss = instrumentation_loss(ref)
    if ref_loss:
        print(f"{name}: BASELINE INSTRUMENTATION LOSS — zero {', '.join(ref_loss)}; rebaseline required before gating.")
        fail = True
        continue
    d_gpu = 100.0 * (cur[metric] - ref[metric]) / ref[metric]
    d_steps = 100.0 * (cur["iterationsAvg"] - ref["iterationsAvg"]) / max(ref["iterationsAvg"], 1e-9)
    png_cur = (work / f"png-{name}" / f"{scene}.png").read_bytes()
    png_ref_path = base / png_dir / f"{scene}.png"
    png_ok = png_ref_path.exists() and png_cur == png_ref_path.read_bytes()
    status = []
    if d_gpu > tol:              status.append(f"GPU REGRESSION +{d_gpu:.1f}%"); fail = True
    elif d_gpu < -tol:           status.append(f"improved {d_gpu:.1f}% (consider --rebaseline)")
    if abs(d_steps) > steps_tol: status.append(f"STEPS DRIFT {d_steps:+.1f}%"); fail = True
    if not png_ok:               status.append("PNG MISMATCH (visual change)"); fail = True
    verdict = "; ".join(status) if status else "ok"
    print(f"{name}: {metric} {ref[metric]:.2f} -> {cur[metric]:.2f} ms ({d_gpu:+.1f}%), "
          f"steps {ref['iterationsAvg']:.1f} -> {cur['iterationsAvg']:.1f} — {verdict}")
sys.exit(1 if fail else 0)
EOF
if [[ $rc -eq 0 ]]; then echo "==> PERF GATE PASSED"; else echo "==> PERF GATE FAILED" >&2; fi
exit $rc
