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
# The profile is IR-level (LLVM instrumentation, not Swift's front-end
# -profile-generate): with Swift 6.4.2 a front-end profile makes the optimizer
# assert in ColdBlockInfo.cpp (inferFromEdgeProfile) when it is used.
#
# The Release configuration of all three apps (Mac, iOS, visionOS) compiles
# against the file through OTHER_SWIFT_FLAGS (-Xfrontend -ir-profile-use=...);
# the Mac one also gives it to Clang (CLANG_USE_OPTIMIZATION_PROFILE). The
# profile is only ever recorded on the Mac: the mobile builds use whatever part
# of it matches their code. Both flags go through -Xfrontend because this
# toolchain's Swift driver accepts -ir-profile-generate / -ir-profile-use and
# then drops them without a word. An archive therefore ships with the profile
# applied; nothing extra to do at release time except refreshing it.
#
# The .profdata is stored in Git LFS (it is over 10 MB and changes wholesale on
# every run), so clones, including Xcode Cloud, get it without running this
# script. Rerun it before a release and commit the new profile so it matches
# the shipped code. Functions that changed since the profile was taken are
# compiled without it (no error), so a stale profile only loses gain.
#
# To check that a build used the profile, compare it against one built with
#   CLANG_USE_OPTIMIZATION_PROFILE=NO OTHER_SWIFT_FLAGS=
# (the __text size and the symbol order differ when the profile was applied).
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
# Always from scratch: an incremental build does not recompile Swift when only
# the instrumentation flags changed, and stale objects carry no counters.
rm -rf "$DERIVED/Build"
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
xcrun llvm-profdata merge -o "$WORK/Threshold.profdata" "${RAW[@]}"
SUMMARY="$(xcrun llvm-profdata show "$WORK/Threshold.profdata")"
echo "$SUMMARY" | sed -n '1,6p'
# An instrumented build whose Swift code carries no counters still links, runs
# and merges: the result is a valid, empty profile that optimizes nothing.
FUNCTIONS="$(echo "$SUMMARY" | sed -n 's/^Total functions: //p')"
if [[ "${FUNCTIONS:-0}" -lt 1000 ]]; then
    echo "ERROR: the profile covers ${FUNCTIONS:-0} functions; the Swift code was not instrumented" >&2
    exit 1
fi
if ! echo "$SUMMARY" | grep -q "^Instrumentation level: IR"; then
    echo "ERROR: expected an IR-level profile (Release passes it with -ir-profile-use)" >&2
    exit 1
fi
cp "$WORK/Threshold.profdata" "$OUT"
echo "Wrote $OUT"
