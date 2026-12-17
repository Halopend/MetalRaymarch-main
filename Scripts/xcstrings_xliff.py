#!/usr/bin/env python3
"""Convert String Catalogs (.xcstrings) to and from XLIFF 1.2, without Xcode.

XLIFF is the localization industry's exchange format (OASIS standard). This
writes the same shape Xcode's .xcloc export uses, so translation tools treat
both alike:

  * one <file> per catalog, original="<catalog path>", source-language="en",
    target-language="<lang>";
  * one <trans-unit> per key, id = the catalog key, with the developer comment
    as <note>;
  * plural forms as separate units, id = "<key>|==|plural.<category>";
  * plural substitutions (%#@name@) as "<key>|==|substitutions.<name>.plural.<category>".

States map as: translated -> state="translated", needs_review ->
"needs-review-translation", new/missing -> "new". Keys marked
shouldTranslate = false are left out.

Usage (from the repository root):
  Scripts/xcstrings_xliff.py export fr-CA [--out Localization/XLIFF] [--untranslated-only]
  Scripts/xcstrings_xliff.py import Localization/XLIFF/fr-CA.xliff [--dry-run]

Import checks that each translation keeps the key's format placeholders
(%@, %lld, %.1f…, positional or not) and refuses the ones that don't. Keys not
in the catalog are reported and skipped.
"""
import argparse
import pathlib
import re
import sys
import xml.etree.ElementTree as ET

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import xcstrings_format  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parent.parent
CATALOGS = [
    "Threshold/Resources/Localizable.xcstrings",
    "Threshold/App/Learning/Resources/Learning.xcstrings",
    "Threshold/Resources/InfoPlist.xcstrings",
    "Threshold/Resources/AppShortcuts.xcstrings",
]
NS = "urn:oasis:names:tc:xliff:document:1.2"
SEP = "|==|"
PLURALS = ["zero", "one", "two", "few", "many", "other"]
STATE_OUT = {"translated": "translated", "needs_review": "needs-review-translation", "new": "new"}
STATE_IN = {"translated": "translated", "final": "translated", "signed-off": "translated",
            "needs-review-translation": "needs_review", "needs-review-l10n": "needs_review",
            "needs-translation": "new", "new": "new"}
SPEC = re.compile(r"%(?:(\d+)\$)?(#@\w+@|arg|lld|llu|ld|lu|d|u|@|lf|f|\.\d+f|\.\d+lf|\.\d+g|g|e)")


def placeholders(text):
    found = []
    for index, match in enumerate(SPEC.finditer(text.replace("%%", ""))):
        found.append((int(match.group(1)) if match.group(1) else index + 1, match.group(2)))
    return sorted(found)


def unit_value(localization):
    unit = (localization or {}).get("stringUnit")
    return (unit["value"], unit.get("state", "translated")) if unit else (None, None)


def units_for(key, entry, lang, source_lang):
    """Yield (id, source, target, state, note) for one catalog entry."""
    locs = entry.get("localizations", {})
    src_loc, tgt_loc = locs.get(source_lang, {}), locs.get(lang, {})
    note = entry.get("comment")
    source, _ = unit_value(src_loc)
    target, state = unit_value(tgt_loc)
    yield key, source if source is not None else key, target, state, note
    for category in PLURALS:
        s = src_loc.get("variations", {}).get("plural", {}).get(category)
        t = tgt_loc.get("variations", {}).get("plural", {}).get(category)
        if s or t:
            sv, _ = unit_value(s)
            tv, ts = unit_value(t)
            yield f"{key}{SEP}plural.{category}", sv or key, tv, ts, note
    names = set(src_loc.get("substitutions", {})) | set(tgt_loc.get("substitutions", {}))
    for name in sorted(names):
        for category in PLURALS:
            s = src_loc.get("substitutions", {}).get(name, {}).get("variations", {}).get("plural", {}).get(category)
            t = tgt_loc.get("substitutions", {}).get(name, {}).get("variations", {}).get("plural", {}).get(category)
            if s or t:
                sv, _ = unit_value(s)
                tv, ts = unit_value(t)
                yield f"{key}{SEP}substitutions.{name}.plural.{category}", sv or "", tv, ts, note


def export(lang, out_dir, untranslated_only):
    ET.register_namespace("", NS)
    xliff = ET.Element(f"{{{NS}}}xliff", {"version": "1.2"})
    count = 0
    for relative in CATALOGS:
        path = ROOT / relative
        if not path.exists():
            continue
        catalog = xcstrings_format.load(path)
        source_lang = catalog.get("sourceLanguage", "en")
        file_el = ET.SubElement(xliff, f"{{{NS}}}file", {
            "original": relative, "source-language": source_lang,
            "target-language": lang, "datatype": "plaintext"})
        body = ET.SubElement(file_el, f"{{{NS}}}body")
        for key in sorted(catalog["strings"]):
            entry = catalog["strings"][key]
            if entry.get("shouldTranslate") is False or not key.strip():
                continue
            for uid, source, target, state, note in units_for(key, entry, lang, source_lang):
                if untranslated_only and target is not None and state == "translated":
                    continue
                tu = ET.SubElement(body, f"{{{NS}}}trans-unit", {"id": uid, "xml:space": "preserve"})
                ET.SubElement(tu, f"{{{NS}}}source").text = source
                if target is not None:
                    ET.SubElement(tu, f"{{{NS}}}target", {"state": STATE_OUT.get(state, "translated")}).text = target
                if note:
                    ET.SubElement(tu, f"{{{NS}}}note").text = note
                count += 1
    out_dir.mkdir(parents=True, exist_ok=True)
    out = out_dir / f"{lang}.xliff"
    ET.indent(xliff)
    ET.ElementTree(xliff).write(out, encoding="UTF-8", xml_declaration=True)
    print(f"{count} units written to {out}")


def set_unit(container, value, state):
    container["stringUnit"] = {"state": state, "value": value}


def import_file(xliff_path, dry_run):
    tree = ET.parse(xliff_path)
    q = lambda tag: f"{{{NS}}}{tag}"
    changed = refused = unknown = 0
    for file_el in tree.getroot().iter(q("file")):
        relative, lang = file_el.get("original"), file_el.get("target-language")
        path = ROOT / relative
        if relative not in CATALOGS or not path.exists() or not lang:
            print(f"skip <file original={relative!r}>: not a known catalog", file=sys.stderr)
            continue
        catalog = xcstrings_format.load(path)
        strings = catalog["strings"]
        for tu in file_el.iter(q("trans-unit")):
            target_el = tu.find(q("target"))
            if target_el is None or target_el.text is None:
                continue
            uid, value = tu.get("id"), target_el.text
            state = STATE_IN.get(target_el.get("state", "translated"), "translated")
            key, _, path_part = uid.partition(SEP)
            if key not in strings:
                unknown += 1
                print(f"unknown key, skipped: {key!r}", file=sys.stderr)
                continue
            source_el = tu.find(q("source"))
            source = source_el.text if source_el is not None and source_el.text else key
            if not path_part.startswith("substitutions") and \
                    sorted(t for _, t in placeholders(source)) != sorted(t for _, t in placeholders(value)):
                refused += 1
                print(f"placeholders differ, refused: {uid!r} -> {value!r}", file=sys.stderr)
                continue
            loc = strings[key].setdefault("localizations", {}).setdefault(lang, {})
            parts = path_part.split(".") if path_part else []
            if not parts:
                set_unit(loc, value, state)
            elif parts[0] == "plural":
                loc.pop("stringUnit", None)
                set_unit(loc.setdefault("variations", {}).setdefault("plural", {}).setdefault(parts[1], {}), value, state)
            elif parts[0] == "substitutions" and len(parts) == 4:
                sub = loc.setdefault("substitutions", {}).setdefault(parts[1], {})
                src_sub = strings[key].get("localizations", {}).get(catalog.get("sourceLanguage", "en"), {}) \
                    .get("substitutions", {}).get(parts[1], {})
                for field in ("argNum", "formatSpecifier"):
                    if field in src_sub:
                        sub.setdefault(field, src_sub[field])
                set_unit(sub.setdefault("variations", {}).setdefault("plural", {}).setdefault(parts[3], {}), value, state)
            else:
                unknown += 1
                continue
            changed += 1
        if not dry_run:
            xcstrings_format.save(path, catalog)
    print(f"{changed} translations imported, {refused} refused, {unknown} skipped"
          + (" (dry run, nothing written)" if dry_run else ""))
    return refused == 0


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    e = sub.add_parser("export")
    e.add_argument("lang")
    e.add_argument("--out", default="Localization/XLIFF")
    e.add_argument("--untranslated-only", action="store_true")
    i = sub.add_parser("import")
    i.add_argument("xliff", nargs="+")
    i.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    if args.command == "export":
        export(args.lang, ROOT / args.out, args.untranslated_only)
    else:
        ok = all(import_file(pathlib.Path(p), args.dry_run) for p in args.xliff)
        sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
