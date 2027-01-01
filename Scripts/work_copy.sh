#!/usr/bin/env bash
# Separate copies of the project for experiments and tests, so this checkout
# holds only finished work. Each is a clone of its own, not a git worktree, in
# ../Work/<topic>, and builds into its own .build folder.
#
# Usage:
#   Scripts/work_copy.sh new <topic> [start]   # branch <topic> from start (default: origin/dev)
#   Scripts/work_copy.sh list
#   Scripts/work_copy.sh finish <topic>        # save its commits here, then delete it
#
# finish stops when the copy has uncommitted changes, stashes, or files of its
# own among the ignored ones. Commits that this checkout does not have yet are kept
# in it under refs/archive/<topic>/, for the app and the repositories inside it.
set -euo pipefail

MAIN="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(dirname "$MAIN")/Work"
PARTS=(Engine WebExport/web)   # the repositories inside this one
[[ "$MAIN" != */Work/* ]] || { echo "Run this from the main checkout." >&2; exit 1; }
stop() { echo "Stopped: $*" >&2; exit 1; }

topic_path() {
    [[ "${1:-}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || stop "give a topic made of letters, digits and dashes"
    echo "$WORK/$1"
}

new_copy() {
    local copy start url part
    copy="$(topic_path "${1:-}")"; start="${2:-origin/dev}"
    [[ ! -e "$copy" ]] || stop "$copy exists already"
    git -C "$MAIN" fetch -q origin
    start="$(git -C "$MAIN" rev-parse --verify "$start^{commit}")"
    url="$(git -C "$MAIN" remote get-url origin)"
    mkdir -p "$WORK"
    git clone -q --no-tags --no-checkout "$MAIN" "$copy"
    # Files come from here; from then on the copy knows only GitHub.
    git -C "$copy" checkout -q -b "$1" "$start"
    for part in "${PARTS[@]}"; do
        # An older commit may not have it.
        git -C "$copy" ls-files --error-unmatch "$part" >/dev/null 2>&1 || continue
        git -C "$copy" config "submodule.$part.url" "$(git -C "$MAIN/$part" rev-parse --absolute-git-dir)"
        git -C "$copy" -c protocol.file.allow=always submodule --quiet update --init "$part"
        git -C "$copy" config "submodule.$part.url" "$(git -C "$MAIN/$part" remote get-url origin)"
        git -C "$copy/$part" remote set-url origin "$(git -C "$MAIN/$part" remote get-url origin)"
        git -C "$copy/$part" fetch -q --prune origin
    done
    git -C "$copy" remote set-url origin "$url"
    git -C "$copy" config core.hooksPath .githooks
    git -C "$copy" fetch -q --prune origin
    echo "Ready: $copy (branch $1)"
}

list_copies() {
    local copy
    for copy in "$WORK"/*/; do
        [[ -d "$copy/.git" ]] || continue
        echo "$(basename "$copy"): $(git -C "$copy" rev-parse --abbrev-ref HEAD), $(git -C "$copy" log -1 --format='%cs %s')"
    done
}

# $1 = repository in the copy, $2 = the same one here, $3 = topic
check_files() {
    local changed own
    changed="$(git -C "$1" status --porcelain --ignore-submodules=all)"
    [[ -z "$changed" ]] || stop "uncommitted changes in $1"$'\n'"$changed"
    [[ -z "$(git -C "$1" stash list)" ]] || stop "$1 has stashes"
    own="$(git -C "$1" ls-files --others --ignored --exclude-standard --directory |
        grep -vE '(^|/)(\.DS_Store|__pycache__/|xcuserdata/|default\.profraw|\.swiftpm/|\.lake/|\.build/)$' || true)"
    [[ -z "$own" ]] || stop "ignored files in $1 that would be lost; move them first"$'\n'"$own"
}

# Whether a commit is on some branch, tag or archive reference of repository $1.
has_commit() {
    git -C "$1" cat-file -e "$2^{commit}" 2>/dev/null &&
        [[ -n "$(git -C "$1" for-each-ref --count=1 --contains "$2")" ]]
}

save_commits() {
    local name commit
    while read -r name commit; do
        has_commit "$2" "$commit" && continue
        git -C "$2" fetch -q --no-tags --no-write-fetch-head --no-recurse-submodules "$1" \
            "+refs/heads/$name:refs/archive/$3/$name"
        echo "  kept $name as refs/archive/$3/$name in $2"
    done < <(git -C "$1" for-each-ref --format='%(refname:lstrip=2) %(objectname)' refs/heads)
    commit="$(git -C "$1" rev-parse HEAD)"
    has_commit "$2" "$commit" || stop "the current commit of $1 is on no branch; give it one first"
}

finish_copy() {
    local copy extra part
    copy="$(topic_path "${1:-}")"
    [[ -d "$copy/.git" ]] || stop "no copy at $copy"
    check_files "$copy"
    for part in "${PARTS[@]}"; do [[ ! -e "$copy/$part/.git" ]] || check_files "$copy/$part"; done
    # Hand-written tools have ended up among the builds before.
    extra="$(find "$copy/.build" -mindepth 1 -maxdepth 1 ! -name '.DS_Store' ! -name 'DerivedData*' ! -name Generated 2>/dev/null || true)"
    [[ -z "$extra" ]] || stop "move or delete these first"$'\n'"$extra"
    save_commits "$copy" "$MAIN" "$1"
    for part in "${PARTS[@]}"; do [[ ! -e "$copy/$part/.git" ]] || save_commits "$copy/$part" "$MAIN/$part" "$1"; done
    rm -rf "$copy"
    echo "Deleted $copy"
}

case "${1:-}" in
    new) shift; new_copy "$@" ;;
    list) list_copies ;;
    finish) shift; finish_copy "$@" ;;
    *) sed -n '2,15p' "$0" >&2; exit 2 ;;
esac
