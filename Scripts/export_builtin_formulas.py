#!/usr/bin/env python3
"""Writes the app's built-in fractals as .threshfx files for the new engine: Engine/Formulas/.

The headers in Threshold/Formulas stay the source. Run again after changing one; --check fails when a
file is out of date. The Mandelbox is left out: it has another signature, and the engine has its own.
Two scenes carry a formula of their own, which is written out too.
"""
import collections, glob, gzip, json, pathlib, re, statistics, sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT = ROOT / "Engine/Formulas"
STEMS = {"kleinian": "Kleinian", "theliPseudoKleinian": "TheliPseudoKleinian", "mandelbulb": "Mandelbulb", "menger": "Menger",
         "quaternionJulia": "QuaternionJulia", "octahedron": "Octahedron", "mengerSphere": "MengerSphere"}

def scenes():
    for path in sorted(glob.glob(str(ROOT / "Threshold/Examples/**/*.thresh"), recursive=True) + glob.glob(str(ROOT / "Threshold/Examples/**/*.threshx"), recursive=True)):
        yield json.loads(gzip.open(path).read())

def without_guard(text, stem):
    """Formulas may be compiled into one program more than once, each in its own namespace."""
    text = re.sub(rf"^#ifndef DE_{stem}_h\n#define DE_{stem}_h\n", "", text, flags=re.M)
    assert re.search(rf"^#endif /\* DE_{stem}_h \*/\s*$", text, flags=re.M), stem
    text = re.sub(rf"^#endif /\* DE_{stem}_h \*/\s*$", "", text, flags=re.M)
    # The app can compile the power in as a constant of its own. Here it is a value like the others.
    return re.sub(r"#ifdef __METAL_VERSION__\n(?:(?!#e).*\n)*#else\n(  #define MB_POWER_CONST .*\n)#endif\n", r"\1", text)

def number(x): return repr(round(float(x), 7))

def pragmas(entry):
    lines = []
    for p in entry["params"]:
        name = p.get("label", p["name"])
        lines.append(f'// @param {p["index"]} "{name}" default={number(p["default"])} min={number(p["min"])} max={number(p["max"])} step={number(p.get("step", 0.01))}' + (" bool" if p.get("isBool") else ""))
    return "\n".join(lines) + "\n"

files, used = {}, collections.defaultdict(list)
embedded = []
for scene in scenes():
    used[scene["fractalType"]].append(scene["fractalIterations"])
    if "metalSource" in scene.get("embeddedFormula", {}): embedded.append(scene["embeddedFormula"])
for entry in json.loads((ROOT / "Threshold/Formulas/catalog.json").read_text())["formulas"]:
    if (stem := STEMS.get(entry["id"])) is None: continue
    source = without_guard((ROOT / f"Threshold/Formulas/{stem}/{stem}.h").read_text(), stem)
    files[entry["name"]] = {"threshfx": 2, "effect": {
        "kind": "fractal", "id": "threshold.builtin." + entry["id"], "name": entry["name"], "author": entry.get("author"), "category": entry["category"],
        "entry": "DE_" + stem, "implicitHelpers": True, "defaultIterations": int(statistics.median(used[entry["id"]] or [8])), "source": pragmas(entry) + source}}
for formula in embedded: files[formula["name"]] = {"version": 1, "formula": formula}

stale = []
for name, content in files.items():
    path, text = OUT / f"{name}.threshfx", json.dumps(content, indent=2, sort_keys=True, ensure_ascii=False) + "\n"
    if path.exists() and path.read_text() == text: continue
    stale.append(path.name)
    if "--check" not in sys.argv: OUT.mkdir(exist_ok=True); path.write_text(text)
if "--check" in sys.argv and stale: sys.exit("Out of date, run Scripts/export_builtin_formulas.py: " + ", ".join(stale))
print(f"{len(files)} formulas, {len(stale)} written" if "--check" not in sys.argv else f"{len(files)} formulas up to date")
