#!/usr/bin/env python3
"""Check Threshold/Rendering/Shaders/Rendering/RayCast.h against the engine.

Compiles RayCast.h as C++ next to the transforms and shapes it mirrors, which
are cut out of the live shader sources at run time (FractalCommon.h and
FractalFormulas.h), so a change to either side is tested against the other.

    python3 Scripts/check_ray_cast.py                 # the check
    python3 Scripts/check_ray_cast.py --scenes 3000   # more random scenes
    python3 Scripts/check_ray_cast.py --render DIR    # also write Menger pictures (.ppm)

Needs a C++17 compiler (c++, clang++ or g++). No Metal toolchain: this checks
the arithmetic in float32, not what the Metal compiler makes of it.
"""
import argparse
import os
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
COMMON = os.path.join(ROOT, "Threshold/Rendering/Shaders/Common/FractalCommon.h")
FORMULAS = os.path.join(ROOT, "Threshold/Formulas/FractalFormulas.h")
RAY_CAST = os.path.join(ROOT, "Threshold/Rendering/Shaders/Rendering")
HARNESS = os.path.join(ROOT, "Scripts/ray_cast_check")

FROM_COMMON = [
    "warpAxisNorm", "warpMirror", "hallMirrorAxis", "warpBoxFold", "warpAlignAxisToY", "warpAzimuth",
    "warpKaleido", "coxeterSphericalPasses", "warpCoxeterFold", "warpPlaneFold", "warpMengerFold",
    "warpTiling", "warpScale", "warpOffsetFold", "warpRotate", "warpTranslate",
]
FROM_FORMULAS = [
    "DE_ConstructionPyramid_Dist", "DE_ConstructionTetrahedron_Dist", "DE_ConstructionIcosahedron_Dist",
    "DE_ConstructionDodecahedron_Dist", "DE_ConstructionCuboctahedron_Dist",
    "DE_ConstructionRhombicDodecahedron_Dist", "DE_ConstructionPrimitive_Shape",
]


def function_source(text, name, path):
    """The first definition of `name`: from FORCE_INLINE to its closing brace."""
    match = re.search(r"FORCE_INLINE\s+[\w:]+\s+" + re.escape(name) + r"\s*\(", text)
    if not match:
        sys.exit(f"check_ray_cast: {name} not found in {path}")
    open_brace = text.index("{", match.end())
    depth, i = 0, open_brace
    while True:
        depth += {"{": 1, "}": -1}.get(text[i], 0)
        i += 1
        if depth == 0:
            break
    body = text[match.start():i]
    # Metal swizzles become the shim's accessors.
    return re.sub(r"\.(xz|xy)\b(?!\()", r".\1()", body)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--scenes", type=int, default=600)
    parser.add_argument("--render", metavar="DIR")
    args = parser.parse_args()

    compiler = next((c for c in ("c++", "clang++", "g++") if shutil.which(c)), None)
    if compiler is None:
        sys.exit("check_ray_cast: no C++ compiler found")

    parts = []
    for path, names in ((COMMON, FROM_COMMON), (FORMULAS, FROM_FORMULAS)):
        with open(path, encoding="utf-8") as handle:
            text = handle.read()
        parts += [function_source(text, name, path) for name in names]

    with tempfile.TemporaryDirectory() as build:
        with open(os.path.join(build, "engine_extract.inc"), "w", encoding="utf-8") as handle:
            handle.write("\n\n".join(parts) + "\n")
        binary = os.path.join(build, "check_ray_cast")
        subprocess.run(
            [compiler, "-std=c++17", "-O2", "-ffp-contract=off", "-I", build, "-I", HARNESS, "-I", RAY_CAST,
             os.path.join(HARNESS, "check.cpp"), "-o", binary],
            check=True)
        command = [binary, str(args.scenes)]
        if args.render:
            os.makedirs(args.render, exist_ok=True)
            command.append(args.render)
        return subprocess.run(command).returncode


if __name__ == "__main__":
    sys.exit(main())
