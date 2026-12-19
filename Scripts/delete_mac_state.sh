#!/usr/bin/env bash
# Permanently remove local macOS state for Threshold and its Quick Look extensions,
# and clean up stale build copies that clutter System Settings > General >
# Login Items & Extensions with "Threshold" Quick Look entries.
#
# Every macOS build Xcode makes is registered with LaunchServices, and each copy
# of Threshold.app brings its two Quick Look extensions along. Old archives and
# throwaway derived-data builds therefore pile up as duplicate extension entries.
# This script unregisters every Threshold copy except the ones in /Applications,
# this repo's .build/DerivedData and ~/Library/Developer/Xcode/DerivedData, and
# deletes the throwaway build folders under /private/tmp and /private/var/folders.
# Xcode archives stay on disk; they are only unregistered.
#
# Usage:
#   Scripts/delete_mac_state.sh                    # preview app state + build copies
#   Scripts/delete_mac_state.sh --delete           # remove both
#   Scripts/delete_mac_state.sh --builds           # preview build copies only
#   Scripts/delete_mac_state.sh --builds --delete  # clean build copies, keep app state
#
# This does not touch iCloud Drive, exported files, or the app installation.

set -euo pipefail

usage() {
    echo "Usage: $0 [--builds] [--delete]" >&2
    exit 2
}

do_delete=0
builds_only=0
for arg in "$@"; do
    case "$arg" in
        --delete) do_delete=1 ;;
        --builds) builds_only=1 ;;
        *) usage ;;
    esac
done

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

library="${HOME:?}/Library"
ids=(
    com.puppypower.Threshold
    com.puppypower.Threshold.QLPreview
    com.puppypower.Threshold.QLThumbnail
)
paths=()

for id in "${ids[@]}"; do
    paths+=(
        "$library/Containers/$id"
        "$library/Containers/$id.dataless"
        "$library/Containers/$id.partial"
        "$library/Application Scripts/$id"
        "$library/Preferences/$id.plist"
        "$library/Caches/$id"
        "$library/Application Support/$id"
        "$library/Saved Application State/$id.savedState"
        "$library/HTTPStorages/$id"
        "$library/WebKit/$id"
        "$library/Logs/$id"
    )
done

existing=()
if [[ "$builds_only" -eq 0 ]]; then
    for path in "${paths[@]}"; do
        if [[ -e "$path" || -L "$path" ]]; then
            existing+=("$path")
        fi
    done
fi

# --- Build copies registered with LaunchServices -----------------------------

keep_copy() {
    case "$1" in
        /Applications/*) return 0 ;;
        "$repo_root"/.build/DerivedData/*) return 0 ;;
        "$HOME"/Library/Developer/Xcode/DerivedData/*/Build/Products/*) return 0 ;;
    esac
    return 1
}

stale_copies=()   # registered copies to unregister (existing or already deleted)
scratch_dirs=()   # throwaway build folders to delete
while IFS= read -r app; do
    [[ -n "$app" ]] || continue
    keep_copy "$app" && continue
    stale_copies+=("$app")
    [[ -e "$app" ]] || continue
    case "$app" in
        /private/tmp/*|/private/var/folders/*)
            # Delete the whole derived-data root, or the folder holding the app.
            if [[ "$app" == */Build/Products/* ]]; then
                dir="${app%%/Build/Products/*}"
            else
                dir="$(dirname "$app")"
            fi
            seen=0
            for d in ${scratch_dirs[@]+"${scratch_dirs[@]}"}; do
                [[ "$d" == "$dir" ]] && seen=1
            done
            [[ "$seen" -eq 1 ]] || scratch_dirs+=("$dir")
            ;;
    esac
done < <("$lsregister" -dump 2>/dev/null |
    sed -nE 's#^path: +(.*/Threshold(TV)?\.app) \(0x[0-9a-f]+\)$#\1#p' | sort -u)

if [[ ${#existing[@]} -eq 0 && ${#stale_copies[@]} -eq 0 ]]; then
    echo "No matching local Threshold files or stale build copies found."
    exit 0
fi

if [[ ${#existing[@]} -gt 0 ]]; then
    echo "Local Threshold files:"
    printf '  %s\n' "${existing[@]}"
    echo
fi

if [[ ${#stale_copies[@]} -gt 0 ]]; then
    echo "Stale Threshold copies to unregister (Login Items & Extensions entries):"
    for app in "${stale_copies[@]}"; do
        if [[ -e "$app" ]]; then
            printf '  %s\n' "$app"
        else
            printf '  %s (already deleted)\n' "$app"
        fi
    done
    echo
fi

if [[ ${#scratch_dirs[@]} -gt 0 ]]; then
    echo "Throwaway build folders to delete:"
    printf '  %s\n' "${scratch_dirs[@]}"
    echo
fi

if [[ "$do_delete" -ne 1 ]]; then
    echo "To permanently clean these up, run: $0 ${*:+$* }--delete"
    exit 0
fi

if [[ ! -t 0 ]]; then
    echo "Run --delete in a terminal so you can confirm the deletion." >&2
    exit 1
fi

if [[ ${#existing[@]} -eq 0 ]]; then
    # Build copies only: no app state to protect.
    read -r -p 'Type DELETE to unregister and delete the build copies above: ' confirmation
    [[ "$confirmation" == "DELETE" ]] || { echo "Cancelled."; exit 1; }
    clean_builds=1
else
    clean_builds=0
fi

clean_build_copies() {
    local app appex dir failed=0
    for app in ${stale_copies[@]+"${stale_copies[@]}"}; do
        if [[ -d "$app/Contents/PlugIns" ]]; then
            for appex in "$app"/Contents/PlugIns/*.appex; do
                [[ -e "$appex" ]] && pluginkit -r "$appex" >/dev/null 2>&1 || true
            done
        fi
        if "$lsregister" -u "$app" >/dev/null 2>&1; then
            echo "Unregistered: $app"
        else
            echo "Failed to unregister: $app" >&2
            failed=1
        fi
    done
    for dir in ${scratch_dirs[@]+"${scratch_dirs[@]}"}; do
        if rm -rf -- "$dir"; then
            echo "Deleted: $dir"
        else
            echo "Failed: $dir" >&2
            failed=1
        fi
    done
    "$lsregister" -gc >/dev/null 2>&1 || true
    return "$failed"
}

if [[ "$clean_builds" -eq 1 ]]; then
    clean_build_copies || { echo "Some build copies could not be cleaned." >&2; exit 1; }
    echo "Stale Threshold build copies cleaned. System Settings may need reopening to refresh."
    exit 0
fi

if pgrep -xq Threshold 2>/dev/null; then
    echo "Quit Threshold before deleting its state." >&2
    exit 1
fi

access_help() {
    cat >&2 <<'EOF'
macOS is blocking access to a Threshold app container.
In System Settings > Privacy & Security > Full Disk Access, enable the app
running this shell (Terminal, iTerm, or Codex). Quit and reopen that app, then
run this script again. sudo does not override macOS privacy protection.
EOF
}

# Check protected containers before deleting any preferences or other state.
# -w catches the common macOS app-container denial, even when POSIX ownership
# and mode bits appear to allow writes.
for path in "${existing[@]}"; do
    if [[ "$path" == "$library/Containers/"* && ! -w "$path" ]]; then
        echo "Cannot write: $path" >&2
        access_help
        exit 1
    fi
done

read -r -p 'Type DELETE to permanently remove the files and build copies above: ' confirmation
if [[ "$confirmation" != "DELETE" ]]; then
    echo "Cancelled."
    exit 1
fi

# Delete the protected containers first. If macOS denies access despite the
# check above, leave the remaining local paths and preference domains alone.
for path in "${existing[@]}"; do
    [[ "$path" == "$library/Containers/"* ]] || continue
    if rm -rf -- "$path"; then
        echo "Deleted: $path"
    else
        echo "Failed: $path" >&2
        access_help
        exit 1
    fi
done

# Ask the preferences daemon to forget these exact app domains, including any
# values it still holds in memory. Remove the on-disk files afterwards.
for id in "${ids[@]}"; do
    if defaults read "$id" >/dev/null 2>&1; then
        defaults delete "$id" >/dev/null
    fi
done

failed=0
for path in "${existing[@]}"; do
    [[ "$path" == "$library/Containers/"* ]] && continue
    if rm -rf -- "$path"; then
        echo "Deleted: $path"
    else
        echo "Failed: $path" >&2
        failed=1
    fi
done

clean_build_copies || failed=1

if [[ "$failed" -ne 0 ]]; then
    echo "Some files could not be deleted. Check Terminal's file access permissions." >&2
    exit 1
fi

echo "Local Threshold state and stale build copies deleted."
