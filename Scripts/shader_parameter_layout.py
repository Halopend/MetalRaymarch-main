"""Uniforms ABI schema shared by the Metal constant and Swift capture generators.

The supported subset is the C/Metal declarations used in ShaderTypes.h. Fail
generation on an unknown declaration so a shader ABI change cannot silently
associate a function constant with the wrong parameter.
"""
import re
from dataclasses import dataclass, field
from itertools import groupby
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
FC_BASE = 128
HEADER = ROOT / "Threshold/Rendering/ShaderTypes.h"
# These values are supplied by the frame clock, tracking, drawable or audio
# analyzer. Scene parameters and their derived constants remain candidates.
LIVE = {
    # Baking the cone-coverage loop changes floating-point rounding. Only the
    # explicit FC_CONE_COVERAGE_AA benchmark opt-in specializes that branch.
    "coneCoverageAAEnabled",
    # A diagnostic view toggle: flipping it must not recompile a pipeline.
    "marchHeatmapEnabled",
    "projectionMatrix", "modelViewMatrix", "inverseModelViewMatrix", "time",
    "limitFlash", "precomputedAudio", "modelToBoundSpaceMatrix",
    "pixelFootprintPerDist", "floorPlane",
    "floorCenterRadius.x", "floorCenterRadius.y", "floorCenterRadius.z",
    "colorScheme.animTime", "colorScheme.edrHeadroom",
    "handField.leftHand", "handField.rightHand",
    "handField.leftForearmA", "handField.leftForearmB",
    "handField.rightForearmA", "handField.rightForearmB",
}

# Every baked integer is an on/off flag, a type or a count, which only changes on
# a click, and is baked by a scene's first compile (FirstCompileSwitches in
# Swift). Except these:
NOT_SWITCHES = {
    # Dragged or picked.
    "fractalIterations", "maxRaySteps", "foldSeams.depth",
    "colorScheme.edgeDetectionWindowRadius",
    "colorScheme.glowColorRGB10", "colorScheme.bloomColorRGB10",
    # Decided by the renderer frame by frame: whether a hand is tracked, and
    # whether a later pass draws the edge outline instead of the scene.
    "handField.enabled", "colorScheme.edgeDetectionEnabled",
}


@dataclass
class Field:
    name: str
    path: str
    metal_type: str
    kind: str
    word_index: int
    word_count: int
    alignment: int  # in 32-bit words
    always_live: bool
    padding: bool
    children: list = field(default_factory=list)

    def scalars(self):
        if self.kind == "scalar":
            yield self
        for child in self.children:
            yield from child.scalars()


def uniform_layout():
    text = re.sub(r"/\*.*?\*/|//[^\n]*", "", HEADER.read_text(), flags=re.S)
    structs = {name: body for body, name in
               re.findall(r"typedef\s+struct\s*\{([^{}]*)\}\s*(\w+)\s*;", text)}
    defines = dict(re.findall(r"^#define\s+(\w+)\s+(\d+)\s*$", text, flags=re.M))

    def parse_decl(decl):
        match = re.fullmatch(r"(\w+)\s+(\w+)\s*(?:\[\s*(\w+)\s*\])?", decl.strip())
        if not match:
            raise ValueError(f"Unsupported Uniforms declaration: {decl}")
        ctype, name, length = match.groups()
        return ctype, name, int(defines.get(length, length)) if length else None

    def build(ctype, name, path, index, length=None, live=False, padding=False):
        live = live or path in LIVE
        padding = padding or name.startswith("_") or name == "pad"
        common = dict(name=name, path=path, word_index=index, always_live=live, padding=padding)
        if length:
            children = []
            for n in range(length):
                child = build(ctype, f"[{n}]", f"{path}[{n}]",
                              index + (children[0].word_count * n if children else 0),
                              live=live, padding=padding)
                children.append(child)
            return Field(**common, metal_type=children[0].metal_type, kind="array",
                         word_count=length * children[0].word_count,
                         alignment=children[0].alignment, children=children)

        if ctype in ("int", "uint32_t", "float"):
            return Field(**common, metal_type="uint" if ctype == "uint32_t" else ctype,
                         kind="scalar", word_count=1, alignment=1)
        vector = re.fullmatch(r"vector_float([234])", ctype)
        if vector:
            width = int(vector[1])
            stride = 4 if width == 3 else width
            children = [build("float", component, f"{path}.{component}", index+n,
                              live=live, padding=padding)
                        for n, component in enumerate("xyzw"[:width])]
            return Field(**common, metal_type=f"float{width}", kind="vector",
                         word_count=stride, alignment=stride, children=children)
        matrix = re.fullmatch(r"matrix_float([234])x([234])", ctype)
        if matrix:
            columns, rows = map(int, matrix.groups())
            stride = 4 if rows == 3 else rows
            children = [build(f"vector_float{rows}", f"[{n}]", f"{path}[{n}]", index+n*stride,
                              live=live, padding=padding) for n in range(columns)]
            return Field(**common, metal_type=f"float{columns}x{rows}", kind="matrix",
                         word_count=columns*stride, alignment=stride, children=children)

        children, offset, alignment = [], 0, 1
        for decl in structs[ctype].split(";"):
            if not decl.strip():
                continue
            subtype, subname, length = parse_decl(decl)
            subpath = f"{path}.{subname}" if path else subname
            child = build(subtype, subname, subpath, index + offset, length, live, padding)
            aligned = (offset + child.alignment - 1) // child.alignment * child.alignment
            if aligned != offset:
                child = build(subtype, subname, subpath, index + aligned, length, live, padding)
            children.append(child)
            offset = aligned + child.word_count
            alignment = max(alignment, child.alignment)
        stride = (offset + alignment - 1) // alignment * alignment
        return Field(**common, metal_type=ctype, kind="structure", word_count=stride,
                     alignment=alignment, children=children)

    return build("Uniforms", "", "", 0)


def switch_words(layout):
    bakeable = [f for f in layout.scalars() if not (f.always_live or f.padding)]
    unknown = NOT_SWITCHES - {f.path for f in bakeable}
    if unknown:
        raise ValueError(f"NOT_SWITCHES names no bakeable field: {sorted(unknown)}")
    return [f.word_index for f in bakeable
            if f.metal_type in ("int", "uint") and f.path not in NOT_SWITCHES]


def emit_swift_layout():
    """Emit compact ranges into each target's generated EmbeddedMetalSources."""
    layout = uniform_layout()
    eligible = {f.word_index for f in layout.scalars() if not (f.always_live or f.padding)}
    ranges = []
    for is_candidate, group in groupby(range(layout.word_count), key=eligible.__contains__):
        if is_candidate:
            span = list(group)
            ranges.append(f"{span[0]}..<{span[-1] + 1}")
    print(f"    static let uniformBakeConstantBase = {FC_BASE}")
    print(f"    static let uniformBakeWordCount = {layout.word_count}")
    print("    static let uniformBakeCandidates: [Range<Int>] = [")
    for span in ranges:
        print(f"        {span},")
    print("    ]")
    print(f"    static let uniformBakeSwitches: [Int] = {switch_words(layout)}")


if __name__ == "__main__":
    emit_swift_layout()
