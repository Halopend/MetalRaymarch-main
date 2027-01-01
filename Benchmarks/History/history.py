#!/usr/bin/env python3
"""Frame times over time, for fixed scenes and settings. See README.md.

  history.py add --device mac-m1-pro --scene "Polychora 24-Cell" --settings mac-app-1440p-turning \\
      --commit b6e389aa --change "Cheaper folds" --session 2026-12-31-polychora --ms 3.65 3.75 3.67
  history.py show [part of a scene, device or settings name]
  history.py check
"""
import argparse, csv, datetime, hashlib, json, pathlib, re, statistics, sys

HERE = pathlib.Path(__file__).resolve().parent
SCENES = HERE.parents[1] / "Threshold/Examples/Scenes"
COLUMNS = ["date", "session", "commit", "engine", "change", "ms", "low", "high", "runs", "scene_file", "note"]


def slug(name):
    return re.sub(r"[^a-z0-9]+", "-", name.lower()).strip("-")


def scene_file(name):
    """A short fingerprint of the bundled scene's file, or nothing when the scene is not in the app."""
    for path in sorted(SCENES.glob("*.thresh*")):
        if slug(re.sub(r"_[0-9A-F]{8}$", "", path.stem)) == slug(name):
            return hashlib.sha256(path.read_bytes()).hexdigest()[:8]
    return ""


def read(path):
    with open(path, newline="") as file:
        return list(csv.DictReader(file))


def add(a):
    if not (HERE / "settings" / f"{a.settings}.json").exists():
        sys.exit(f"No settings/{a.settings}.json. Describe the combination there first.")
    path = HERE / "results" / slug(a.device) / slug(a.scene) / f"{a.settings}.csv"
    path.parent.mkdir(parents=True, exist_ok=True)
    is_new = not path.exists()
    row = dict(date=a.date, session=a.session, commit=a.commit, engine=a.engine, change=a.change,
               ms=f"{statistics.median(a.ms):.2f}", low=f"{min(a.ms):.2f}", high=f"{max(a.ms):.2f}",
               runs=a.runs or len(a.ms), scene_file=scene_file(a.scene), note=a.note)
    with open(path, "a", newline="") as file:
        writer = csv.DictWriter(file, COLUMNS, lineterminator="\n")
        if is_new:
            writer.writeheader()
        writer.writerow(row)
    print(path.relative_to(HERE))


def show(a):
    for path in sorted((HERE / "results").rglob("*.csv")):
        name = str(path.relative_to(HERE / "results").with_suffix(""))
        if slug(a.find) not in slug(name):
            continue
        print(f"\n{name}")
        first = before = None
        for row in read(path):
            ms = float(row["ms"])
            marks = []
            if before:
                marks.append(f"{(ms / float(before['ms']) - 1) * 100:+.0f}%")
                if row["session"] != before["session"]:
                    marks.append("other session")
                if row["scene_file"] != before["scene_file"]:
                    marks.append("THE SCENE CHANGED")
            first = first or ms
            print(f"  {row['date']}  {row['commit']:<9} {ms:7.1f} ms ({row['low']} to {row['high']})"
                  f"  {ms / first:4.2f}x first  {', '.join(marks):<22} {row['change']}")
            before = row


def check(_):
    problems = []
    for path in (HERE / "settings").glob("*.json"):
        json.loads(path.read_text())
    for path in (HERE / "results").rglob("*.csv"):
        if len(path.relative_to(HERE / "results").parts) != 3:
            problems.append(f"{path}: expected results/<device>/<scene>/<settings>.csv")
        if not (HERE / "settings" / f"{path.stem}.json").exists():
            problems.append(f"{path}: no settings/{path.stem}.json")
        rows = read(path)
        if not rows or list(rows[0]) != COLUMNS:
            problems.append(f"{path}: wrong columns")
    print("\n".join(problems) or "History is in order")
    sys.exit(bool(problems))


parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
commands = parser.add_subparsers(required=True)
p = commands.add_parser("add"); p.set_defaults(run=add)
for name in ("device", "scene", "settings", "commit", "change", "session"):
    p.add_argument(f"--{name}", required=True)
p.add_argument("--ms", required=True, type=float, nargs="+", help="one number for each run")
p.add_argument("--runs", type=int, help="how many runs, when --ms is already median, low and high")
p.add_argument("--engine", default="", help="the engine's commit")
p.add_argument("--note", default="")
p.add_argument("--date", default=datetime.date.today().isoformat())
p = commands.add_parser("show"); p.set_defaults(run=show); p.add_argument("find", nargs="?", default="")
commands.add_parser("check").set_defaults(run=check)
arguments = parser.parse_args()
arguments.run(arguments)
