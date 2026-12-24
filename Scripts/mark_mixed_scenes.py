#!/usr/bin/env python3
"""Validate or stamp `"mixedModeScene": true` in Threshold/Examples/Mixed.

Xcode's synchronized folders flatten bundled resources into the app-bundle
root, so the runtime can't tell which folder a scene file shipped in. The
Mixed browse section instead keys off the `mixedModeScene` field in the file.
Scenes SAVED while Mixed immersion is active get the flag automatically; run
this script after dropping older scene files into Examples/Mixed:

    python3 Scripts/mark_mixed_scenes.py
    python3 Scripts/mark_mixed_scenes.py --check
"""
import argparse
import gzip
import json
import pathlib
import sys

parser = argparse.ArgumentParser()
parser.add_argument(
    "--check",
    action="store_true",
    help="report unmarked scenes without modifying them",
)
args = parser.parse_args()

root = pathlib.Path(__file__).resolve().parent.parent / "Threshold" / "Examples" / "Mixed"
if not root.is_dir():
    sys.exit(f"missing folder: {root}")

changed = 0
unmarked = []
for path in sorted(p for p in root.rglob("*") if p.suffix.lower() in (".thresh", ".threshx", ".threshscene", ".threshmp")):
    contents = path.read_bytes()
    if contents.startswith(b"THRSCN"):
        sys.exit(f"{path.name} uses the old private envelope; convert it first with "
                 "Scripts/scenes.sh compress Threshold/Examples --recursive")
    # Compressed scenes are ordinary gzip around the JSON.
    compressed = contents.startswith(b"\x1f\x8b")
    if compressed:
        contents = gzip.decompress(contents)
    data = json.loads(contents.decode("utf-8"))
    if data.get("mixedModeScene") is True:
        continue
    if args.check:
        unmarked.append(path.relative_to(root.parent.parent.parent))
        continue
    data["mixedModeScene"] = True
    if compressed:
        # Keep the file compressed, in the compact form the app writes; no
        # timestamp, so the output is reproducible.
        text = json.dumps(data, separators=(",", ":"), sort_keys=True, ensure_ascii=False)
        path.write_bytes(gzip.compress(text.encode("utf-8"), compresslevel=9, mtime=0))
    else:
        path.write_text(json.dumps(data, indent=2, sort_keys=False) + "\n")
    changed += 1
    print(f"marked {path.name}")

if unmarked:
    print("Mixed scenes missing `mixedModeScene: true`:", file=sys.stderr)
    for path in unmarked:
        print(f"  {path}", file=sys.stderr)
    sys.exit(1)

if args.check:
    print("all mixed scenes are marked")
    sys.exit(0)

print(f"{changed} file(s) updated")
