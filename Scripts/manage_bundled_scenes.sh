#!/bin/bash
# Turns scene files that carry Metal source into managed scenes: references
# only (.thresh), with the formulas they name written out as formula files.
# See Scripts/manage_bundled_scenes.swift for what it does and its options.
#
# Compiles the same Swift the app runs for opening and storing a scene (what
# the Xcode project gives ThresholdPreviewKit, without the drawing) and runs it
# from the repository root.
#
# Usage:  bash Scripts/manage_bundled_scenes.sh [--dry-run] [--embed ID]... [SCENES_DIR]...
#         With no folder, every folder of bundled scenes is converted.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEVELOPER_DIR="$(bash "$REPO/Scripts/select_developer_dir.sh")"
export DEVELOPER_DIR

BUILD="$(mktemp -d)"
trap 'rm -rf "$BUILD"' EXIT

"$REPO/Scripts/generate_metal_embeds.sh" --output "$BUILD/EmbeddedMetalSources.swift"

FILES=()
while IFS= read -r p; do FILES+=("$REPO/$p"); done < <(
  plutil -convert json -o - "$REPO/Threshold.xcodeproj/project.pbxproj" | python3 -c '
import json, sys
objects = json.load(sys.stdin)["objects"]
kit = next(k for k, o in objects.items() if o["isa"] == "PBXNativeTarget" and o["name"] == "ThresholdPreviewKit")
files = next(o["membershipExceptions"] for o in objects.values() if o["isa"] == "PBXFileSystemSynchronizedBuildFileExceptionSet" and o["target"] == kit)
drawing = ("Rendering/QuickLook/", "Rendering/Core/EngineTrial.swift", "Rendering/Core/HeadMirrors.swift")
print("\n".join("Threshold/" + f for f in files if not f.startswith(drawing)))'
  echo "ThresholdQuickLook/Shared/RenderKitStubs.swift"
)
[[ ${#FILES[@]} -ge 30 ]] || { echo "closure too small (${#FILES[@]}): the project lists too few"; exit 2; }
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
