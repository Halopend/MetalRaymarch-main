#!/bin/bash
# App Store screenshots, rendered straight from the renderer at Apple's exact
# sizes, then laid out per language as store-listing images.
#
# Stage 1 (render): drives the Mac app's offscreen benchmark harness
# (MacBenchmarkHarness, PLAN mode), so every image goes through the shipping
# raymarch + resolve chain (`off@1` = full resolution through the resolve, so
# output filters show). One app launch renders every scene × platform, at
# --supersample × the store size, downscaled to <out>/<platform>/NN-<scene>.png.
#
# Stage 2 (compose): for every caption language, lays each render out as a store
# image (blurred backdrop from the render, headline + subline, a drawn iPhone /
# iPad / MacBook or a floating visionOS window) in
# <out>/Store/<locale>/<platform>/NN-<scene>.png. Made by
# Scripts/marketing_compose.swift; takes seconds, so caption edits only need
# --compose-only.
#
# Usage:
#   Scripts/marketing_renders.sh [--app PATH] [--scenes FILE|"A,B,C"] [--out DIR]
#                                [--platforms mac,iphone,ipad,vision,duo]
#                                [--locales en-US,fr-FR,...] [--supersample N]
#                                [--captions DIR] [--compose-only] [--survey]
#
#   --app          unsigned ThresholdMac .app (default: the Scripts/build.sh mac
#                  output under $THRESHOLD_DERIVED_DATA_PATH or .build/DerivedData).
#                  Must be UNSIGNED: a signed build is sandboxed and cannot write PNGs.
#   --scenes       one scene name per line (# comments allowed), or "A,B,C".
#                  Default: Sources/Marketing/screenshot-scenes.txt. Order = App
#                  Store order (the first 3 show in search results).
#   --out          output root (default: Sources/Marketing/Screenshots, gitignored).
#   --platforms    subset of mac,iphone,ipad,vision,duo (default: all five; duo = iPhone Duo inner display).
#   --locales      caption languages to compose (default: every <locale>.txt in
#                  the captions folder). Folder names match App Store Connect /
#                  fastlane locale codes.
#   --supersample  render at N× and downscale (default 2: smooth edges, resolved
#                  fine detail; renders take well under a second each).
#   --captions     folder of <locale>.txt (default: Sources/Marketing/Captions).
#                  Each file: "Headline | Subline" per screenshot in scene order,
#                  plus "@<platform> N | Headline | Subline" lines overriding
#                  line N on one device.
#   --compose-only skip rendering; re-compose from the renders already in <out>.
#   --survey       render EVERY keyboard-switchable scene once at 960x600 into
#                  <out>/survey/, for picking scenes. No captions.
#
# Sizes (App Store Connect, the one required size per family; Apple scales down
# for smaller devices): iPhone 6.9" 1320x2868, iPad 13" 2064x2752,
# Mac 2880x1800, Apple Vision Pro 3840x2160.
#
# Quality: the renderer's speed shortcuts are off for these stills
# (coneMarchStrength=0, distanceLODStrength=0, baseMaxRaySteps=512).
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP=""
SCENES_ARG="$REPO/Sources/Marketing/screenshot-scenes.txt"
OUT="$REPO/Sources/Marketing/Screenshots"
CAPTIONS="$REPO/Sources/Marketing/Captions"
PLATFORMS="mac,iphone,ipad,vision,duo"
LOCALES=""
SUPERSAMPLE=2
SURVEY=0
COMPOSE_ONLY=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --app) APP="$2"; shift 2 ;;
    --scenes) SCENES_ARG="$2"; shift 2 ;;
    --out) OUT="$2"; shift 2 ;;
    --platforms) PLATFORMS="$2"; shift 2 ;;
    --locales) LOCALES="$2"; shift 2 ;;
    --supersample) SUPERSAMPLE="$2"; shift 2 ;;
    --captions) CAPTIONS="$2"; shift 2 ;;
    --compose-only) COMPOSE_ONLY=1; shift ;;
    --survey) SURVEY=1; shift ;;
    -h|--help) sed -n 2,51p "$0"; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done
[[ $SURVEY == 1 ]] && SUPERSAMPLE=1
[[ "$SUPERSAMPLE" =~ ^[1-4]$ ]] || { echo "--supersample must be 1-4" >&2; exit 2; }

# Full Xcode (not CommandLineTools), the same resolver build.sh uses.
DEVELOPER_DIR="$(bash "$REPO/Scripts/select_developer_dir.sh")"; export DEVELOPER_DIR

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
touch "$WORK/start"

echo "==> compiling the compositor"
xcrun -sdk macosx swiftc -O "$REPO/Scripts/marketing_compose.swift" -o "$WORK/compose"

size_of() { case "$1" in iphone) echo 1320x2868 ;; ipad) echo 2064x2752 ;; mac) echo 2880x1800 ;; vision) echo 3840x2160 ;; duo) echo 2007x2853 ;; survey) echo 960x600 ;; esac; }

# ---------------------------------------------------------------- stage 1: render
if [[ $COMPOSE_ONLY == 0 ]]; then
  if [[ -z "$APP" ]]; then
    DD="${THRESHOLD_DERIVED_DATA_PATH:-$REPO/.build/DerivedData}"
    APP="$(find "$DD/Build/Products" -maxdepth 2 -name 'Threshold.app' -path '*/Release/*' 2>/dev/null | head -1)"
    [[ -n "$APP" ]] || APP="$(find "$DD/Build/Products" -maxdepth 2 -name 'Threshold.app' 2>/dev/null | head -1)"
  fi
  BIN="$APP/Contents/MacOS/Threshold"
  [[ -x "$BIN" ]] || { echo "No Mac app binary at '$BIN' — run Scripts/build.sh mac or pass --app" >&2; exit 2; }
  if codesign -d --entitlements - "$APP" 2>/dev/null | grep -q "app-sandbox"; then
    echo "FATAL: $APP is sandboxed (signed); build unsigned with Scripts/build.sh mac" >&2; exit 2
  fi

  python3 - "$WORK/plan.json" "$SCENES_ARG" "$PLATFORMS" "$SURVEY" "$SUPERSAMPLE" <<'EOF'
import json, os, sys
plan_path, scenes_arg, platforms, survey = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4] == "1"
ss = int(sys.argv[5])
SIZES = {"iphone": (1320, 2868), "ipad": (2064, 2752), "mac": (2880, 1800), "vision": (3840, 2160), "duo": (2007, 2853)}
# A handful of frames is plenty: we want the picture, not timings. The speed
# shortcuts (cone marching, distance LOD) trade detail for frame rate; stills
# don't need the frame rate.
defaults = {"frames": 2, "warmup": 4, "settleSeconds": 2.5, "png": True,
            "upscale": ["off@1"], "waitLiterals": True,
            "qc": {"coneMarchStrength": 0, "distanceLODStrength": 0, "baseMaxRaySteps": 512}}
jobs = []
if survey:
    jobs.append({"name": "survey", "scene": "*", "size": "960x600"})
else:
    if os.path.isfile(scenes_arg):
        names = [l.split("#", 1)[0].strip() for l in open(scenes_arg, encoding="utf-8")]
    else:
        names = scenes_arg.split(",")
    names = [n.strip() for n in names if n.strip()]
    if not names:
        sys.exit("no scenes given")
    plats = [p.strip() for p in platforms.split(",") if p.strip()]
    for p in plats:
        if p not in SIZES:
            sys.exit(f"unknown platform '{p}' (mac, iphone, ipad, vision, duo)")
    # Scene-major: consecutive jobs on one scene skip the reload + settle.
    for i, n in enumerate(names, 1):
        for p in plats:
            w, h = SIZES[p]
            # Name encodes platform/order/scene; the shell side files it away.
            jobs.append({"name": f"{p}__{i:02d}__{n}", "scene": n, "size": f"{w * ss}x{h * ss}"})
json.dump({"defaults": defaults, "jobs": jobs}, open(plan_path, "w"), indent=1)
print(f"plan: {len(jobs)} job(s) at {ss}x supersampling")
EOF

  mkdir -p "$WORK/png"
  echo "==> rendering with $APP"
  # MARCH_GUIDE=0: every ray starts cold, so the image does not depend on earlier frames.
  # FORMAT=f16: draw into the shipping view's rgba16Float target, not the 8-bit default.
  env THRESHOLD_BENCHMARK=1 \
      THRESHOLD_BENCHMARK_PLAN="$WORK/plan.json" \
      THRESHOLD_BENCHMARK_OUT="$WORK/results.json" \
      THRESHOLD_BENCHMARK_PNG_DIR="$WORK/png" \
      THRESHOLD_BENCHMARK_FORMAT=f16 \
      THRESHOLD_BENCHMARK_MARCH_GUIDE=0 \
      THRESHOLD_BENCHMARK_UPSCALE_FRAMES=2 \
      "$BIN" > "$WORK/app.log" 2>&1 || true
  grep -E "FATAL|WARN" "$WORK/app.log" | sed 's/^/    /' || true

  n=0
  for f in "$WORK"/png/*-off@1.png; do
    [[ -e "$f" ]] || continue
    stem="$(basename "$f" -off@1.png)"
    if [[ $SURVEY == 1 ]]; then platform=survey; name="${stem#survey-}"
    else platform="${stem%%__*}"; rest="${stem#*__}"; name="${rest%%__*}-${rest#*__}"; fi
    mkdir -p "$OUT/$platform"
    "$WORK/compose" downscale "$f" "$OUT/$platform/${name//\//_}.png" "$(size_of "$platform")"
    n=$((n + 1))
  done
  [[ $n -gt 0 ]] || { echo "FATAL: no images produced — see the warnings above" >&2; exit 1; }
  echo "==> wrote $n render(s) under $OUT"
fi

# --------------------------------------------------------------- stage 2: compose
if [[ $SURVEY == 0 ]]; then
  python3 - "$OUT" "$CAPTIONS" "$PLATFORMS" "$LOCALES" > "$WORK/jobs.tsv" <<'EOF'
import os, re, sys
out, cap_dir, platforms, locales = sys.argv[1:5]
plats = [p.strip() for p in platforms.split(",") if p.strip()]
if locales:
    locs = [l.strip() for l in locales.split(",") if l.strip()]
else:
    locs = sorted(f[:-4] for f in os.listdir(cap_dir) if f.endswith(".txt"))
def lang_of(loc):  # CoreText language for glyph choice: ja, ko, zh-Hans, zh-Hant, ar…
    return loc if loc.startswith("zh-") else loc.split("-")[0]
for loc in locs:
    path = os.path.join(cap_dir, loc + ".txt")
    if not os.path.isfile(path):
        sys.exit(f"no captions for {loc} ({path})")
    base, over = [], {}
    for raw in open(path, encoding="utf-8"):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        m = re.match(r"@(\w+)\s+(\d+)\s*\|(.*)$", line)
        if m:
            over[(m.group(1), int(m.group(2)))] = m.group(3)
        else:
            base.append(line)
    for p in plats:
        src_dir = os.path.join(out, p)
        if not os.path.isdir(src_dir):
            continue
        for f in sorted(os.listdir(src_dir)):
            m = re.match(r"(\d+)-.*\.png$", f)
            if not m:
                continue
            i = int(m.group(1))
            text = over.get((p, i)) or (base[i - 1] if i <= len(base) else None)
            if text is None:
                print(f"warning: {loc} has no caption {i}; {p}/{f} skipped", file=sys.stderr)
                continue
            head, _, sub = (s.strip() for s in text.partition("|"))
            dst = os.path.join(out, "Store", loc, p, f)
            print("\t".join([p, lang_of(loc), os.path.join(src_dir, f), dst, head, sub]))
EOF
  if [[ -s "$WORK/jobs.tsv" ]]; then
    echo "==> composing $(wc -l < "$WORK/jobs.tsv" | tr -d ' ') store layout(s) under $OUT/Store"
    "$WORK/compose" batch "$WORK/jobs.tsv"
  else
    echo "==> no renders or captions to compose"
  fi
fi

# Sanity: App Store Connect rejects images with an alpha channel or a wrong size.
bad=0
while IFS= read -r -d '' png; do
  platform="$(basename "$(dirname "$png")")"
  info="$(sips -g hasAlpha -g pixelWidth -g pixelHeight "$png")"
  w="$(awk '/pixelWidth/{print $2}' <<<"$info")"; h="$(awk '/pixelHeight/{print $2}' <<<"$info")"
  grep -q "hasAlpha: yes" <<<"$info" && { echo "  ALPHA  $png"; bad=1; }
  [[ "${w}x${h}" == "$(size_of "$platform")" ]] || { echo "  SIZE ${w}x${h}  $png"; bad=1; }
done < <(find "$OUT" -name '*.png' -newer "$WORK/start" -print0)
[[ $bad == 0 ]] || { echo "FATAL: some images have alpha or the wrong size" >&2; exit 1; }
echo "==> all new images opaque and at the exact store size"
