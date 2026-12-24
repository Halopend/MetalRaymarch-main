#!/bin/bash
# Turns scene files that carry Metal source into managed scenes: references
# only (.thresh), with the formulas they name written out as formula files.
# See Scripts/manage_bundled_scenes.swift for what it does and its options.
#
# Compiles the same Swift the app runs for opening and storing a scene (the
# Quick Look closure from ThresholdQuickLook/wire_quicklook.rb, so it cannot
# drift) and runs it from the repository root.
#
# Usage:  bash Scripts/manage_bundled_scenes.sh [--dry-run] [--embed ID]... [SCENES_DIR]...
#         With no folder, every folder of bundled scenes is converted.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEVELOPER_DIR="$(bash "$REPO/Scripts/select_developer_dir.sh")"
export DEVELOPER_DIR

WIRE="$REPO/ThresholdQuickLook/wire_quicklook.rb"
BUILD="$(mktemp -d)"
trap 'rm -rf "$BUILD"' EXIT

"$REPO/Scripts/generate_metal_embeds.sh" --output "$BUILD/EmbeddedMetalSources.swift"

FILES=()
while IFS= read -r p; do FILES+=("$REPO/$p"); done < <(
  awk 'f && /^\]/ {exit} /SHARED_SOURCES *= *\[/ {f=1} f' "$WIRE" \
    | grep -oE '"(Threshold|ThresholdQuickLook)/[^"]+\.swift"' | tr -d '"' | sort -u
)
[[ ${#FILES[@]} -ge 30 ]] || { echo "closure too small (${#FILES[@]}): SHARED_SOURCES parse failed"; exit 2; }
FILES+=("$BUILD/EmbeddedMetalSources.swift" "$REPO/Scripts/manage_bundled_scenes.swift")

xcrun -sdk macosx swiftc -Onone -target arm64-apple-macos26.0 \
  -import-objc-header "$REPO/Threshold/Rendering/ShaderTypes.h" \
  -framework Metal -framework MetalKit -framework ModelIO -framework AppKit \
  "${FILES[@]}" -o "$BUILD/manage-bundled-scenes"

cd "$REPO"
HAS_FOLDER=0
for arg in "$@"; do [[ -d "$arg" ]] && HAS_FOLDER=1; done
if [[ $HAS_FOLDER -eq 1 ]]; then
  "$BUILD/manage-bundled-scenes" "$@"
else
  "$BUILD/manage-bundled-scenes" "$@" \
    "Threshold/Examples/Scenes" \
    "Threshold/Examples/Mixed" "Threshold/Examples/Music Presets"
fi
