#!/usr/bin/env bash
# Compiles the Verified Engine's shaders for the app's own formulas and scenes into the app, so that opening one does not
# compile them on the device. The app finds each by the hash of its source, and compiles what is not here as before.
# Xcode runs this for the iPhone and Vision Pro apps, and once for the Mac app and its Quick Look extensions. By hand: precompile_engine_shaders.sh <work folder> <output file> [sdk]
# In Xcode it runs in the script sandbox: it reads only what the build phase lists as inputs, and writes only the listed output and
# the target's own temporary folder. In a folder under /tmp the sandbox stops nothing, so check a change to this somewhere else.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${1:-${TARGET_TEMP_DIR:?}/EngineShaders}"
OUT="${2:-${TARGET_BUILD_DIR:?}/${UNLOCALIZED_RESOURCES_FOLDER_PATH:?}/VerifiedEngine/Shaders.pack}"
SDK="${3:-${PLATFORM_NAME:-macosx}}"
case "$SDK" in
    macosx) TARGET="air64-apple-macos${MACOSX_DEPLOYMENT_TARGET:-26.0}" ;;
    iphoneos) TARGET="air64-apple-ios${IPHONEOS_DEPLOYMENT_TARGET:-26.0}" ;;
    iphonesimulator) TARGET="air64-apple-ios${IPHONEOS_DEPLOYMENT_TARGET:-26.0}-simulator" ;;
    xros) TARGET="air64-apple-xros${XROS_DEPLOYMENT_TARGET:-26.0}" ;;
    xrsimulator) TARGET="air64-apple-xros${XROS_DEPLOYMENT_TARGET:-26.0}-simulator" ;;
    *) echo "error: no shader target for $SDK" >&2; exit 1 ;;
esac

# The tool runs on the Mac that builds, whatever it builds for. It is made again when its own source changed. The compiler for
# shaders comes from the Mac's SDK too: it is the same one, and the target says what the shaders are for.
mkdir -p "$WORK/compiled-$SDK" "$(dirname "$OUT")"
CODE=("$ROOT"/Engine/Sources/VerifiedEngine/*.swift "$ROOT/Scripts/precompile_engine_shaders.swift")
STAMP="$(cat "${CODE[@]}" | shasum | cut -d' ' -f1)"
if [[ ! -x "$WORK/tool-$STAMP" ]]; then
    rm -f "$WORK"/tool-*
    env -u SDKROOT xcrun --sdk macosx swiftc -O -wmo -swift-version 6 -module-name PrecompileEngineShaders \
        -target "$(uname -m)-apple-macos15.0" "${CODE[@]}" -o "$WORK/tool-$STAMP"
fi
rm -rf "$WORK/sources"
UPSCALED=""; case "$SDK" in xros|xrsimulator) UPSCALED="upscaled" ;; esac
"$WORK/tool-$STAMP" "$ROOT" "$WORK/sources" $UPSCALED

# A file is named after its source, so one that is there already is up to date. Each path goes in as an argument: xargs -I refuses
# ones over 255 bytes, as those under Xcode's own build folder are.
export SDK TARGET WORK
find "$WORK/sources" -name '*.metal' -print0 | xargs -0 -P "$(sysctl -n hw.ncpu)" -n 1 bash -c '
    set -euo pipefail; name="$(basename "$1" .metal)"; done="$WORK/compiled-$SDK/$name.metallib"
    [[ -f "$done" ]] && exit 0
    env -u SDKROOT xcrun --sdk macosx metal -w -target "$TARGET" "$1" -o "$done.new" && mv "$done.new" "$done"' _

# One file for the app, since the sandbox wants every output by name: a line for each shader with its hash and length, an empty line,
# then the shaders in the same order.
python3 - "$WORK/sources" "$WORK/compiled-$SDK" "$OUT" <<'PACK'
import pathlib, sys
sources, compiled, out = map(pathlib.Path, sys.argv[1:])
shaders = [(f.stem, (compiled / f"{f.stem}.metallib").read_bytes()) for f in sorted(sources.glob("*.metal"))]
pack = "".join(f"{name} {len(data)}\n" for name, data in shaders).encode() + b"\n" + b"".join(data for _, data in shaders)
if not out.exists() or out.read_bytes() != pack: out.write_bytes(pack)
PACK
