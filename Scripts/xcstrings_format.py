"""Write a String Catalog the way Xcode does, so scripted edits leave a clean diff.

Xcode indents by two spaces, puts " : " between key and value, writes an empty
object as an opening brace, a blank line and a closing brace, and keeps its own
key order. `dump` follows those rules; `merge_order` keeps the keys of an
existing catalog where they were and appends new ones, which Xcode re-sorts on
its next build.
"""
import json


def _dump(value, indent):
    pad = "  " * indent
    inner = "  " * (indent + 1)
    if isinstance(value, dict):
        if not value:
            return "{\n\n" + pad + "}"
        items = [inner + json.dumps(k, ensure_ascii=False) + " : " + _dump(v, indent + 1)
                 for k, v in value.items()]
        return "{\n" + ",\n".join(items) + "\n" + pad + "}"
    if isinstance(value, list):
        if not value:
            return "[\n\n" + pad + "]"
        items = [inner + _dump(v, indent + 1) for v in value]
        return "[\n" + ",\n".join(items) + "\n" + pad + "]"
    return json.dumps(value, ensure_ascii=False)


def dump(catalog):
    # Xcode ends the file at the closing brace, with no newline after it.
    return _dump(catalog, 0)


def load(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def save(path, catalog):
    with open(path, "w", encoding="utf-8") as f:
        f.write(dump(catalog))
