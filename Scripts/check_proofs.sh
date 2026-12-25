#!/bin/bash
# Checks the Lean proofs behind Context/VERIFIED_ENGINE_SPEC.md:
#   1. every proof builds;
#   2. every law the spec's tables name exists;
#   3. none of them rests on an unfinished proof or an extra axiom.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="$HOME/.elan/bin:$PATH"
command -v lake >/dev/null || { echo "Lean is not installed. See Proofs/README.md." >&2; exit 1; }
cd "$root/Proofs"
lake build

# Laws are the backticked names in the last column of the tables in section 7.
laws="$(awk '/^## 7\. /{on=1;next} /^## 8\. /{on=0} on && /^\|/' "$root/Context/VERIFIED_ENGINE_SPEC.md" \
  | awk -F'|' '{print $(NF-1)}' | grep -o '`[^`]*`' | tr -d '`' | sort -u)"
[ -n "$laws" ] || { echo "No laws found in the spec." >&2; exit 1; }

file="$(mktemp -d)/Check.lean"
trap 'rm -rf "$(dirname "$file")"' EXIT
{ echo "import ThresholdProofs"; for law in $laws; do echo "#print axioms Threshold.$law"; done; } > "$file"
out="$(lake env lean "$file" 2>&1)" || { echo "$out" >&2; exit 1; }
# Every proof may use only Lean's three standard axioms.
bad="$(printf '%s\n' "$out" | tr '\n' ' ' | grep -o '\[[^]]*\]' | tr -d '[] ' | tr ',' '\n' \
  | grep -vxE 'propext|Classical\.choice|Quot\.sound' || true)"
[ -z "$bad" ] || { echo "Proofs rest on: $bad" >&2; echo "$out" >&2; exit 1; }
echo "$(printf '%s\n' "$laws" | wc -l | tr -d ' ') laws in the spec are proven."
