#!/bin/bash
# Renders one plan from shots.py through the patched Mac app.
#   Scripts/app_preview/render.sh APP PLAN.json
# APP must be an UNSIGNED ThresholdMac build with video-harness.patch applied.
# Run one render at a time: parallel ones starve each other of memory and CPU.
set -euo pipefail
app=$1 plan=$(cd "$(dirname "$2")" && pwd)/$(basename "$2")
store=$(mktemp -d); trap 'rm -rf "$store"' EXIT   # empty store = bundled scenes only
log="${plan%.json}.log"
THRESHOLD_BENCHMARK=1 THRESHOLD_BENCHMARK_FORMAT=f16 THRESHOLD_BENCHMARK_STORE_ROOT="$store" \
  THRESHOLD_VIDEO_PLAN="$plan" "$app/Contents/MacOS/Threshold" > "$log" 2>&1 || true
grep -E 'shot|FATAL|retry' "$log" || true
want=$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["shots"]))' "$plan")
got=$(grep -c 'done status=0' "$log" || true)
if grep -q 'FATAL\|specialized=false' "$log" || [ "$got" != "$want" ]; then
  echo "render: $got of $want shots finished, or one was not fully compiled; see $log" >&2; exit 1
fi
