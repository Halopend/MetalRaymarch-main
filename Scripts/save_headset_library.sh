#!/usr/bin/env bash
# Saves the scene library of a Vision Pro app before a new build is installed
# over it. Nothing is saved when the library is the same as the newest copy.
#
# Usage: Scripts/save_headset_library.sh <device id> [bundle id]
# Copies go to Archive/headset-library/<date and time>/ next to this checkout.
set -euo pipefail

device="${1:?Usage: $(basename "$0") <device id> [bundle id]}"
app="${2:-com.puppypower.ThresholdMeasuring}"
copies="$(cd "$(dirname "$0")/../.." && pwd)/Archive/headset-library/$app"
new="$(mktemp -d)"
trap 'rm -rf "$new"' EXIT

xcrun devicectl device copy from --device "$device" --domain-type appDataContainer \
    --domain-identifier "$app" --source Documents/Threshold --destination "$new/Threshold" >/dev/null
[[ -n "$(find "$new/Threshold" -type f -print -quit)" ]] || { echo "The headset gave no files." >&2; exit 1; }

newest="$(ls -d "$copies"/*/ 2>/dev/null | tail -1 || true)"
if [[ -n "$newest" ]] && diff -rq "$new/Threshold" "${newest}Threshold" >/dev/null; then
    echo "Unchanged since $(basename "$newest"); nothing saved."
    exit 0
fi
to="$copies/$(date '+%Y-%m-%d-%H%M%S')"
mkdir -p "$to"
cp -Rp "$new/Threshold" "$to/"
echo "Saved to $to"
