#!/usr/bin/env bash
# Makes Finder use the Quick Look extensions of one build of the Mac app.
#
# macOS knows every copy of Threshold.app that was ever built or opened on a Mac, and of several with the same identifier it
# goes on using an older one, also after a newer one is built. This takes the other copies off its list, but for one in
# /Applications. It deletes no file: opening or building a copy puts it back on the list.
#
# Usage: Scripts/quicklook_use_build.sh [path/to/Threshold.app]     without a path, the newest signed copy that macOS knows
set -euo pipefail
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
IDENTIFIER="${THRESHOLD_BUNDLE_IDENTIFIER:-com.puppypower.Threshold}"
INSIDE=Contents/PlugIns/ThresholdQLThumbnail.appex

copies() { "$LSREGISTER" -dump | sed -n "s#^path: *\(/.*\)/$INSIDE (0x.*#\1#p" | sort -u; }
is_ours() { [[ ! -d "$1" || "$(defaults read "$1/Contents/Info" CFBundleIdentifier 2>/dev/null)" == "$IDENTIFIER" ]]; }

keep="${1:-}"
if [[ -z "$keep" ]]; then
    while IFS= read -r app; do
        is_ours "$app" && codesign --verify "$app/$INSIDE" 2>/dev/null || continue
        [[ -z "$keep" || "$app/$INSIDE/Contents/MacOS/ThresholdQLThumbnail" -nt "$keep/$INSIDE/Contents/MacOS/ThresholdQLThumbnail" ]] && keep="$app"
    done < <(copies)
else
    keep="$(cd "$keep" && pwd -P)"
fi
# An unsigned extension is never started.
codesign --verify "$keep/$INSIDE" 2>/dev/null || { echo "error: no signed Threshold.app with Quick Look extensions: ${keep:-none known}" >&2; exit 1; }

while IFS= read -r app; do
    [[ "$app" == "$keep" || "$app" == /Applications/* ]] && continue
    is_ours "$app" || continue
    for name in ThresholdQLThumbnail ThresholdQLPreview; do pluginkit -r "$app/Contents/PlugIns/$name.appex" >/dev/null 2>&1 || true; done
    "$LSREGISTER" -u "$app" >/dev/null 2>&1 || true
    echo "off the list: $app"
done < <(copies)
"$LSREGISTER" -f "$keep"
for name in ThresholdQLThumbnail ThresholdQLPreview; do pluginkit -a "$keep/Contents/PlugIns/$name.appex"; done
# What runs keeps the copy it started with. macOS starts these again when they are needed.
killall ThresholdQLThumbnail ThresholdQLPreview com.apple.quicklook.ThumbnailsAgent 2>/dev/null || true
qlmanage -r cache >/dev/null 2>&1 || true
echo "Finder now uses: $keep"
