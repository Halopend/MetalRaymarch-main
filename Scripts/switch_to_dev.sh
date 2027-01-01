#!/usr/bin/env bash
# Move this folder to the latest dev, with the Engine commit that dev names.
#
# Usage: Scripts/switch_to_dev.sh
#
# On a branch that does not have this script yet, run dev's copy from the folder:
#   git fetch origin dev && git show origin/dev:Scripts/switch_to_dev.sh | bash
#
# It never stashes, discards or overwrites anything. It stops when the app or
# Engine/ has uncommitted changes, when Engine/ has commits that are on no branch,
# and when dev here and dev on GitHub have gone separate ways.

set -euo pipefail

stop() { echo "Stopped: $*" >&2; exit 1; }

# One function, read whole before it runs: switching branches replaces this file.
main() {
    # Piped into bash there is no script file, so the current folder counts.
    if [[ -f "${BASH_SOURCE[0]:-}" ]]; then cd "$(dirname "${BASH_SOURCE[0]}")"; fi
    cd "$(git rev-parse --show-toplevel)"
    [[ -d Threshold.xcodeproj ]] || stop "$PWD is not the Threshold folder."

    # Engine on another commit than the branch names is fine: that is what gets fixed.
    local changes
    changes="$(git status --short --ignore-submodules=all)"
    [[ -z "$changes" ]] || stop "the app has uncommitted changes. Commit them first."$'\n'"$changes"
    git diff --cached --quiet --ignore-submodules=none -- Engine ||
        stop "a new Engine commit is staged in the app but not committed. Commit it first."

    if [[ -e Engine/.git ]]; then
        changes="$(git -C Engine status --short)"
        [[ -z "$changes" ]] || stop "Engine has uncommitted changes. Commit them first."$'\n'"$changes"
        changes="$(git -C Engine log --oneline HEAD --not --branches --remotes --tags)"
        [[ -z "$changes" ]] || stop "Engine has commits that are on no branch. Keep them with: git -C Engine branch <name>"$'\n'"$changes"
    fi

    git fetch --quiet origin dev:refs/remotes/origin/dev || stop "could not get dev from GitHub. Nothing was changed."
    if git show-ref --verify --quiet refs/heads/dev; then
        git merge-base --is-ancestor dev origin/dev || git merge-base --is-ancestor origin/dev dev ||
            stop "dev here and dev on GitHub each have commits the other lacks. Nothing was changed."
        git switch --quiet --no-overwrite-ignore dev || stop "git could not switch to dev."
        git merge --quiet --ff-only --no-overwrite-ignore origin/dev || stop "on dev, but git could not bring it up to date."
    else
        git switch --quiet --no-overwrite-ignore --create dev --track origin/dev || stop "git could not switch to dev."
    fi

    git submodule --quiet sync --recursive
    if [[ -e Engine/.git ]]; then
        git -C Engine fetch --quiet origin '+refs/heads/*:refs/remotes/origin/*' ||
            stop "on dev, but could not get Engine from GitHub. Run this again."
        git -C Engine checkout --quiet --no-overwrite-ignore --detach "$(git rev-parse HEAD:Engine)" ||
            stop "on dev, but git could not move Engine to the commit dev names."
    fi
    git submodule --quiet update --init --recursive --checkout || stop "on dev, but Engine could not be updated. Run this again."

    echo "App:    dev, $(git log -1 --format='%h %s')"
    echo "Engine: $(git -C Engine log -1 --format='%h %s')"
}

main "$@"
exit
