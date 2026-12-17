#!/usr/bin/env bash
# Export or import translations as Xcode Localization Catalogs (.xcloc).
#
# An .xcloc bundle holds an XLIFF 1.2 file (Localized Contents/<lang>.xliff),
# the source strings with comments, and optional screenshots. XLIFF is the
# industry exchange format: translators and translation-management tools
# (Crowdin, Lokalise, Phrase, Smartling, memoQ, Trados…) open it directly.
#
# Usage:
#   Scripts/l10n_xcloc.sh export [lang ...]   # default: fr-CA en-CA
#   Scripts/l10n_xcloc.sh import <path.xcloc|path.xliff> [...]
#
# Exports go to Localization/Export/. Xcode builds the project to extract
# strings, so an export also refreshes every String Catalog.
#
# Without Xcode (CI, Linux), Scripts/xcstrings_xliff.py converts the catalogs
# to and from XLIFF directly.

set -euo pipefail
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_ROOT"
DEVELOPER_DIR="$(bash "$REPO_ROOT/Scripts/select_developer_dir.sh")"
export DEVELOPER_DIR
PROJECT="Threshold.xcodeproj"

command="${1:-}"; shift || true
case "$command" in
    export)
        languages=("$@")
        [[ ${#languages[@]} -eq 0 ]] && languages=(fr-CA en-CA)
        out="$REPO_ROOT/Localization/Export"
        mkdir -p "$out"
        args=()
        for language in "${languages[@]}"; do args+=(-exportLanguage "$language"); done
        xcodebuild -exportLocalizations -project "$PROJECT" -localizationPath "$out" "${args[@]}"
        echo "Exported ${languages[*]} to $out"
        ;;
    import)
        [[ $# -eq 0 ]] && { echo "usage: $0 import <path.xcloc|path.xliff> ..." >&2; exit 2; }
        for path in "$@"; do
            xcodebuild -importLocalizations -project "$PROJECT" -localizationPath "$path"
        done
        ;;
    *)
        sed -n '2,17p' "$0"; exit 2 ;;
esac
