#!/usr/bin/env python3
"""Add display text that Xcode cannot extract to Localizable.xcstrings.

Xcode fills the catalog from literals it can see in SwiftUI views. Text that
reaches the screen through a String (a slider `title:`, a row `label:`, a scene
tag, a render path name) is shown with `displayKey` or `localizedDisplay`, and
has to be listed by hand. This script lists it: it collects `title:` and
`label:` string literals plus the fixed names below, and adds any that are
missing as manual keys. It never removes or changes an existing entry.

Run from the repository root:  python3 Scripts/collect_display_keys.py

With --check it writes nothing and fails when a key is missing from the
catalog, or when any String Catalog has text without a translation in every
language of TRANSLATIONS. CI runs it, so new text ships translated.
"""
import json
import pathlib
import re
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import xcstrings_format  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parent.parent
CATALOG = ROOT / "Threshold" / "Resources" / "Localizable.xcstrings"
SOURCES = ROOT / "Threshold"
# The free Quick Look app has a catalog of its own.
CATALOG_FOLDERS = [SOURCES, ROOT / "ThresholdQuickLook"]
# Languages every translatable entry must have. en-CA only holds spelling
# differences, so it is not required.
TRANSLATIONS = ["fr-CA"]

# Text used as an identifier in code or in saved files, and shown translated.
FIXED = [
    "Blackout", "Experimental", "Pure Math", "Traditional",  # built-in scene tags
    "Direct", "Spatial", "Temporal", "Basic",                # render path names
    "Value",
]

# Queue labels, defaults keys and the like: lowercase, dotted or dashed, no spaces.
MACHINE_NAME = re.compile(r"^[a-z0-9_.\-:/]+$|^[\w\-]+(\.[\w\-]+)+$|^(Mac (Temporal|Upscale)|Viewport Basic Upscale) ")
LITERAL = re.compile(
    r'\b(?:title|label|tagline|amountLabel|axisLabel):\s*"((?:[^"\\]|\\.)+)"')
# Transform names are the second, unlabelled argument of a descriptor.
DESCRIPTOR_NAME = re.compile(r'WarpDescriptor\(\.\w+,\s*"((?:[^"\\]|\\.)+)"')
AXIS_LABEL = re.compile(r'\baxisLabel:\s*"((?:[^"\\]|\\.)+)"')
# Add-menu families: the raw value is the display text.
FAMILY = re.compile(r'^\s*case \w+\s*=\s*"([A-Z][^"]*)"\s*$', re.M)
MODEL = SOURCES / "Parameters" / "SpaceWarpStackModel.swift"
NAME = re.compile(r'\bname:\s*"((?:[^"\\]|\\.)+)"')
DISPLAY_NAME = re.compile(r'\bdisplayName:\s*"((?:[^"\\]|\\.)+)"')
# Built-in fractal type descriptions (Parameters page), see FractalModelType.summary.
SUMMARY = re.compile(r'\bsummary:\s*"((?:[^"\\]|\\.)+)"')
NAMED_TABLES = [
    ("Parameters/ControlSpec.swift", NAME),
    ("Parameters/ParameterNodeSystem.swift", NAME),
    ("App/Catalog/FractalTypeDescriptor.swift", DISPLAY_NAME),
    ("App/Catalog/FractalTypeDescriptor.swift", SUMMARY),
]
# Bundled effects and primitives: names, descriptions and parameter names, plus
# the onboarding rows, which look their text up from a String.
DESCRIPTION = re.compile(r'\b(?:formulaDescription:|description =)\s*"((?:[^"\\]|\\.)+)"')
PARAMETER = re.compile(r'FormulaParamDescriptor\(index: \d+, name:\s*"((?:[^"\\]|\\.)+)"')
PRAGMA = re.compile(r'^\s*// @param \d+ "([^"]+)"', re.M)
# Control names in effect source, in Swift or in a bundled .threshfx file
# (JSON, so the quotes are escaped): parameters, choices, sections and groups.
ANNOTATION = re.compile(r'// @(?:param\s+\d+|choice\s+\d+|section|group)\s+\\?"([^"\\]+)\\?"')
EFFECT_NAME = re.compile(r'\bid:[^\n]*, name:\s*"((?:[^"\\]|\\.)+)"')
DETAIL = re.compile(r'\bdetail:\s*"((?:[^"\\]|\\.)+)"')
NAMED_TABLES += [
    ("Formulas/EmbeddedFormula.swift", DESCRIPTION),
    ("App/Onboarding/FirstLaunchWindowView.swift", DETAIL),
] + [(path, pattern)
     for path in ("Parameters/SurfaceEffectConfig.swift", "Rendering/CustomFilterPipelines.swift",
                  "Formulas/BundledFilterEffects.swift")
     for pattern in (DESCRIPTION, PARAMETER, PRAGMA, EFFECT_NAME)]
RAW_VALUE_TITLES = [
    "App/Navigation/NavigationDestinations.swift",
    "Views/FractalGridView.swift",
]


def unescape(text):
    """Swift literal escapes that change the text the reader sees."""
    text = re.sub(r"\\u\{([0-9A-Fa-f]+)\}", lambda m: chr(int(m.group(1), 16)), text)
    return text.replace('\\"', '"')


def collect():
    keys = set(FIXED)
    for path in SOURCES.rglob("*.swift"):
        for match in LITERAL.finditer(path.read_text(encoding="utf-8")):
            text = match.group(1)
            # An interpolated literal is built at run time and has no fixed key.
            if "\\(" not in text and not MACHINE_NAME.match(text):
                keys.add(unescape(text))
    model = MODEL.read_text(encoding="utf-8")
    keys.update(unescape(m.group(1)) for m in DESCRIPTOR_NAME.finditer(model))
    keys.update(m.group(1) for m in FAMILY.finditer(model))
    # Axis sliders are titled "<axis label> X", "… Y" and "… Z".
    # Names declared in tables: controls, built-in formulas.
    for relative, pattern in NAMED_TABLES:
        text = (SOURCES / relative).read_text(encoding="utf-8")
        keys.update(unescape(m.group(1)) for m in pattern.finditer(text))
    # Enums whose raw value is both the saved name and the text shown.
    for relative in RAW_VALUE_TITLES:
        text = (SOURCES / relative).read_text(encoding="utf-8")
        keys.update(m.group(1) for m in FAMILY.finditer(text))
    for label in {"Axis"} | {m.group(1) for m in AXIS_LABEL.finditer(model)}:
        keys.update(f"{label} {axis}" for axis in "XYZ")
    for path in list(SOURCES.rglob("*.swift")) + list(SOURCES.rglob("*.threshfx")):
        keys.update(m.group(1) for m in ANNOTATION.finditer(path.read_text(encoding="utf-8")))
    # Built-in formulas: the names their controls, sections and groups are shown
    # by. An XYZ set is headed by the words its three labels share.
    catalog = json.loads((SOURCES / "Formulas" / "catalog.json").read_text(encoding="utf-8"))
    for formula in catalog["formulas"]:
        keys.update(m.group(1) for line in formula.get("layout", [])
                    for m in ANNOTATION.finditer("// " + line))
        for p in formula["params"]:
            if p.get("isHidden"):
                continue
            label = p.get("label") or p["name"]
            keys.add(label)
            if label.endswith(" X"):
                keys.add(label[:-2])
            if p.get("rangeGroup"):
                keys.add(p["rangeGroup"])
    # A formula file that ships with the app is listed in the pickers under
    # its own name, description and category, and a control declared in its
    # `params` list instead of its source is shown by that name.
    for path in SOURCES.rglob("*.threshfx"):
        document = json.loads(path.read_text(encoding="utf-8"))
        effect = document.get("effect") or document.get("formula") or {}
        for field in ("name", "description", "formulaDescription", "category"):
            if isinstance(effect.get(field), str) and effect[field].strip():
                keys.add(effect[field])
        keys.update(p["name"] for p in effect.get("params") or [] if p.get("name"))
    return keys


def check():
    """Report missing keys and untranslated text; return the process exit code."""
    problems = []
    strings = json.loads(CATALOG.read_text(encoding="utf-8"))["strings"]
    problems += [f"{CATALOG.name}: no entry for {key!r}"
                 for key in sorted(collect()) if key not in strings]
    for catalog in sorted(path for folder in CATALOG_FOLDERS for path in folder.rglob("*.xcstrings")):
        for key, entry in json.loads(catalog.read_text(encoding="utf-8"))["strings"].items():
            if entry.get("shouldTranslate", True) is False or entry.get("extractionState") == "stale":
                continue
            for language in TRANSLATIONS:
                text = json.dumps(entry.get("localizations", {}).get(language, {}))
                if '"value"' not in text or '"state": "new"' in text or '"needs_review"' in text:
                    problems.append(f"{catalog.name}: {key!r} has no {language} translation")
    for line in problems:
        print(line)
    print(f"{len(problems)} localization problems" if problems else "Localization is complete")
    return 1 if problems else 0


def main():
    if "--check" in sys.argv[1:]:
        sys.exit(check())
    catalog = {"sourceLanguage": "en", "strings": {}, "version": "1.0"}
    if CATALOG.exists():
        catalog = json.loads(CATALOG.read_text(encoding="utf-8"))
    strings = catalog.setdefault("strings", {})
    added = sorted(key for key in collect() if key not in strings)
    for key in added:
        strings[key] = {"extractionState": "manual"}
    CATALOG.parent.mkdir(parents=True, exist_ok=True)
    # Xcode's own layout, so the diff shows only the added keys.
    xcstrings_format.save(CATALOG, catalog)
    print(f"{len(added)} keys added, {len(strings)} in the catalog")


if __name__ == "__main__":
    main()
