#!/usr/bin/env bash
# Regenerate the Mac optimization profile that Release builds compile against.
#
#   Scripts/pgo.sh
#
# 1. Builds ThresholdMac in the PGO configuration (optimized + instrumented).
# 2. Runs Baselines/perf-matrix/plan-pgo.json through the benchmark harness; the
#    instrumented app writes its execution counts on exit.
# 3. Merges them into OptimizationProfiles/Threshold.profdata.
#
# The Mac Release configuration passes that file to Clang
# (CLANG_USE_OPTIMIZATION_PROFILE). Swift does not use it by default: with
# Swift 6.4.2 the optimizer asserts in ColdBlockInfo.cpp (inferFromEdgeProfile)
# on this profile and the build fails. To retry with a newer toolchain:
#   xcodebuild ... -configuration Release THRESHOLD_SWIFT_PGO=YES CLANG_COVERAGE_MAPPING=NO
# and, if that builds, set THRESHOLD_SWIFT_PGO = YES in the Release configuration.
# Rerun this script before a release so the profile matches the shipped code,
# and commit the new .profdata.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_ROOT"
DEVELOPER_DIR="$(bash Scripts/select_developer_dir.sh)"
export DEVELOPER_DIR

DERIVED="$REPO_ROOT/.build/PGO"
WORK="$REPO_ROOT/.build/pgo-training"
OUT="$REPO_ROOT/OptimizationProfiles/Threshold.profdata"
PLAN="${THRESHOLD_PGO_PLAN:-Baselines/perf-matrix/plan-pgo.json}"

rm -rf "$WORK"
mkdir -p "$WORK/raw" "$(dirname "$OUT")"

echo "==> Building instrumented ThresholdMac (PGO configuration)"
xcodebuild build -project Threshold.xcodeproj -scheme ThresholdMac -configuration PGO \
    -destination 'platform=macOS' -derivedDataPath "$DERIVED" \
    CODE_SIGNING_ALLOWED=NO CLANG_COVERAGE_MAPPING=NO > "$WORK/build.log" 2>&1 \
    || { tail -40 "$WORK/build.log" >&2; echo "ERROR: instrumented build failed ($WORK/build.log)" >&2; exit 1; }

APP="$DERIVED/Build/Products/PGO/Threshold.app"

echo "==> Running the training workload ($PLAN)"
LLVM_PROFILE_FILE="$WORK/raw/threshold-%p.profraw" \
    python3 Scripts/perf_matrix.py run --app "pgo=$APP" --plan "$PLAN" \
    --launches 1 --out "$WORK/run" > "$WORK/run.log" 2>&1 \
    || { tail -20 "$WORK/run.log" | cut -c1-400 >&2; echo "ERROR: training run failed ($WORK/run.log)" >&2; exit 1; }
if grep -q "WARN scene not found" "$WORK/run.log"; then
    grep -o "WARN scene not found: '[^']*'" "$WORK/run.log" | sort -u >&2
    echo "ERROR: the plan names scenes that are not staged; fix $PLAN" >&2
    exit 1
fi

shopt -s nullglob
RAW=("$WORK"/raw/*.profraw)
if [[ ${#RAW[@]} -eq 0 ]]; then
    echo "ERROR: the instrumented app wrote no .profraw" >&2
    exit 1
fi

echo "==> Merging ${#RAW[@]} raw profile(s)"
xcrun llvm-profdata merge -o "$OUT" "${RAW[@]}"
xcrun llvm-profdata show "$OUT" | sed -n '1,6p'
echo "Wrote $OUT"
