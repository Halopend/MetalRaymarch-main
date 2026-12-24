#!/usr/bin/env python3
"""Regenerate the scene fixtures of the transform-pair benchmark.

Every pair is two scene files made from ONE base scene (fixtures/bases/*.json),
so camera, lighting, colour, quality, ray steps, shadows and every effect are
identical, and only the geometry differs:

    A  the shape as one condensed distance-estimator formula (a fractal type)
    B  the same shape as a primitive plus a transform-stack group

Run it after changing a base or a recipe below; it rewrites fixtures/*.thresh
and pairs.json. Python 3 standard library only.

    python3 Benchmarks/TransformPairs/make_fixtures.py
"""

import copy
import json
import pathlib
import uuid

HERE = pathlib.Path(__file__).resolve().parent
FIXTURES = HERE / "fixtures"
BASES = FIXTURES / "bases"
NAMESPACE = uuid.UUID("6f0f3f0e-5a0b-4f57-9a55-7d0c1a2b3c4d")


def stable_id(text):
    return str(uuid.uuid5(NAMESPACE, text)).upper()


def freeze(node):
    """Switch off everything that moves or listens, in the top-level fields and
    in their sceneState copies alike. Pairs are measured as still frames."""
    if isinstance(node, list):
        for item in node:
            freeze(item)
        return
    if not isinstance(node, dict):
        return
    for key, value in node.items():
        if isinstance(value, dict) and "enabled" in value and (key.endswith("Effect") or key == "handAttraction"):
            value["enabled"] = False
        if key in ("musicReactiveMappings",):
            node[key] = []
        if key in ("lightingPlay", "colorSchemeAutoTransition", "infiniteZoomEnabled",
                   "fractalAudioReactiveEnabled", "hueRotateEnabled"):
            node[key] = False
        if key == "lightMotionSpeed":
            node[key] = 0
        freeze(node[key])


def set_geometry(scene, *, fractal_type, params, ops, iterations, extra=None):
    """Write the geometry in the top-level fields and in sceneState, which the
    app reads first; the two copies must agree."""
    geometry = scene["sceneState"]["geometry"]
    scene["fractalType"] = geometry["fractalType"] = fractal_type
    if params is None:
        scene.pop("formulaParamValues", None)
        geometry.pop("formulaParamValues", None)
    else:
        padded = list(params) + [0.0] * (16 - len(params))
        scene["formulaParamValues"] = list(padded)
        geometry["formulaParamValues"] = list(padded)
    scene["spaceWarpOps"] = copy.deepcopy(ops)
    scene["sceneState"]["space"]["warpStack"] = copy.deepcopy(ops)
    # The iteration count of the formula. A construction primitive ignores it;
    # it is still written on both sides so the quality block is identical.
    scene["fractalIterations"] = iterations
    scene["sceneState"]["quality"]["baseFractalIterations"] = iterations
    for key, value in (extra or {}).items():
        scene[key] = value
        if key in geometry:
            geometry[key] = value
    scene.pop("embeddedFormula", None)


def set_view(scene, view):
    geometry = scene["sceneState"]["geometry"]
    for key, value in (view or {}).items():
        scene[key] = value
        geometry[key] = value


def set_color_mapping(node, mode):
    """Gradient mapping mode (ColorMappingMode raw value) in every copy."""
    if isinstance(node, dict):
        if "mappingMode" in node:
            node["mappingMode"] = mode
        for value in node.values():
            set_color_mapping(value, mode)


# Colour that both forms compute the same way. Orbit Trap, Iterations, Angle
# and Blended read orbit data, which a formula and a stack produce differently.
# Normal mapping uses the surface normal for a warped primitive and for Menger,
# but the orbit trap direction for every other formula (FragmentRaymarch.h), so
# it only matches on Menger. Z-Depth is one flat gradient colour on both sides:
# the picture is then lighting and shadow over the geometry alone.
FLAT_COLOR = 2


def group(ops, *, name, passes, mode, key):
    group_id = stable_id(f"{key}/group/{name}")
    out = []
    for index, op in enumerate(ops):
        entry = {"axis": [0, 1, 0], "p1": 0, "p2": 0, "strength": 1, "isEnabled": True}
        entry.update(op)
        entry.update({"id": stable_id(f"{key}/op/{name}/{index}"), "groupID": group_id,
                      "groupIterations": passes, "groupMode": mode, "groupName": name})
        out.append(entry)
    return out


# Transform type numbers are WarpType raw values (SpaceWarpStackModel.swift).
BOX_FOLD, SPHERE_FOLD, PLANE_FOLD, MENGER_FOLD, SCALE, TRANSLATE, MANDELBULB_STEP = 3, 4, 12, 13, 15, 21, 27
# Construction primitive selectors (formula parameter 0).
SPHERE, BULB_SEED = 0, 13


# What the renderer does differently for the two sides of a pair, beyond
# evaluating a formula or walking a stack. The report prints these with each
# pair. Every line was checked against the code it names; check again when
# that code changes.
#
# Over-relaxation: SceneRaymarch.h clamps the step multiplier to the profile's
# omegaCap and, with Smart Advance on (the default), leads by up to
# 1 + 3 (omegaCap - 1).
def march_caveat(a_type, a_cap, a_hit, a_start):
    b_cap, b_hit, b_start = 1.2, 1.0, 0.05      # .constructionPrimitive
    text = (f"March tuning (FractalModelType.deMarchProfile): A marches with the {a_type} profile, "
            f"over-relaxation cap {a_cap} (Smart Advance lead up to {1 + 3 * (a_cap - 1):.1f}); "
            f"B with the construction-primitive profile, cap {b_cap} (lead up to {1 + 3 * (b_cap - 1):.1f}).")
    if (a_hit, a_start) == (b_hit, b_start):
        return text + f" Hit threshold scale {b_hit} and start distance {b_start} are the same on both sides."
    return text + (f" A accepts a hit at {a_hit} of the standard threshold and starts {a_start} from the camera; "
                   f"B at {b_hit} and {b_start}. A has to march closer to the surface than B.")


REFINE_CAVEAT = ("Hit position: a hit on a warped primitive (B) is interpolated along the ray "
                 "(refineHit in SceneWithCache); a formula's hit (A) is taken where the march stopped.")
JACOBIAN_CAVEAT = ("Normals: A reads its normal from the formula's analytic Jacobian, with no extra distance "
                   "evaluations (GetNormal, Color.h). That path is left wherever a world field (safety bubble, "
                   "scene primitive, hand) reaches the hit; this pair runs with the bubble off, as its scene "
                   "files author it, and has none of the others, so it holds for every hit. B takes three "
                   "finite-difference probes, each a full walk of the stack.")


def shadow_caveat(reduced, passes):
    return (f"Shadows: A's shadow marches evaluate the formula at {reduced} of {passes} iterations "
            f"(ReducedSecondaryIterations in Color.h, applied by FragmentRaymarch.h); B's run all {passes} "
            f"passes of the stack. `--set shadows=false` takes shadow marches out of both sides.")


GENERAL_PATH = "general group path"
FAST_PATH = "hand-written fast path"


def menger(passes):
    """Menger sponge, scale 3, offset (1,1,1).

    One formula pass is abs, sort descending, z = 3z - 2, then z.z += 2 where
    z.z < -1. The stack pass is Menger Fold, Scale 3, Translate (-2,-2,-2) and
    a Plane Fold on z at -1, which mirrors where the formula shifts; the two
    differ only in the sign of z, which the next abs (or the final length)
    removes. The surfaces are the same.

    The distances are not: the formula divides by dr = 3 dr + 1, which after N
    passes is (3^(N+1) - 1) / 2, while N Scale ops divide by 3^N, so the bare
    stack reports a distance about 1.5 times larger and marches in fewer,
    longer steps. The fifth op puts the two on the same footing: a one-pass
    recurrence group holding Scale s = a - 1 turns p into a p and the divisor D
    into (2 - a) D. With a = 2 / (1 + rho), rho = dr / 3^N, and a sphere of
    radius a, the result is (|z| - 1) / dr, the formula's own estimate.
    """
    key = f"menger-{passes}"
    rho = ((3 ** (passes + 1) - 1) / 2) / 3 ** passes
    a = 2 / (1 + rho)
    ops = group([
        {"type": MENGER_FOLD},
        {"type": SCALE, "strength": 3},
        {"type": TRANSLATE, "axis": [-2, -2, -2]},
        {"type": PLANE_FOLD, "axis": [0, 0, 1], "p1": -1},
    ], name="Menger Sponge", passes=passes, mode="repeatOutput", key=key)
    ops += group([{"type": SCALE, "strength": round(a - 1, 8)}],
                 name="Menger Distance", passes=1, mode="mandelboxRecurrence", key=key)
    return {
        "name": key,
        "base": "menger-stack-base.json",
        "title": f"Menger {passes}",
        "iterations": passes,
        "a": {"fractal_type": "menger", "params": [3, 1, 1, 1], "ops": []},
        "b": {"fractal_type": "constructionPrimitive", "params": [SPHERE, round(a, 8)], "ops": ops},
        "note": f"Formula at {passes} iterations against Sphere + four-op group at {passes} passes, "
                f"plus the one-op distance correction (sphere radius {a:.6f}).",
        "path": GENERAL_PATH,
        "caveats": [
            march_caveat("Menger", 1.6, 1.0, 0.05),
            REFINE_CAVEAT,
            "Normals and shadows are the same on both sides: three probes at full depth for the normal, "
            "and the Simple surface effect of these fixtures marches no shadows.",
        ],
    }


def mandelbox(passes, scale):
    """Mandelbox, folding limit 1, inner radius 0.5, outer radius 1.

    The stack is Box Fold, Sphere Fold, Scale in a recurrence group (+ p0 each
    pass) over a sphere of radius |scale - 1|. The formula ends with
    (|p| - |scale - 1|) / w - |scale|^(1 - N); the stack has no way to state
    that last constant, so its surface sits |scale|^(1 - N) further out. At
    scale 2.8 and 10 passes that is 0.00009 scene units.
    """
    key = f"mandelbox-{passes}"
    ops = group([
        {"type": BOX_FOLD, "p1": 1, "axis": [1, 1, 1]},
        {"type": SPHERE_FOLD, "p1": 0.5, "p2": 1},
        {"type": SCALE, "strength": scale},
    ], name="Mandelbox", passes=passes, mode="mandelboxRecurrence", key=key)
    # Min Distance divides the formula's scale (RenderPrecompute); 1 leaves it
    # alone. The catalog default is 0.8, which makes the formula's scale 3.5.
    shape = {"fractalScale": scale, "foldingLimit": 1, "sphereRadius": 0.5, "minDistance": 1.0}
    return {
        "name": key,
        "base": "mandelbox-stack-base.json",
        "title": f"Mandelbox {passes}",
        "iterations": passes,
        # The whole box in frame: its half-size is 2 (s + 1) / (s - 1).
        "view": {"scale": 0.17},
        "color_mapping": FLAT_COLOR,
        # Formula parameters 0-2 are Min Distance, Folding Limit, Sphere Radius;
        # they override the scene's own fields of the same names.
        "a": {"fractal_type": "mandelbox", "params": [1.0, 1, 0.5], "ops": [], "extra": shape},
        "b": {"fractal_type": "constructionPrimitive", "params": [SPHERE, abs(scale - 1)], "ops": ops,
              "extra": shape},
        "note": f"Formula at {passes} iterations, scale {scale}, against Sphere + Box Fold / Sphere Fold / Scale "
                f"recurrence group at {passes} passes. The stack takes the hand-written three-op fast path.",
        "path": FAST_PATH,
        "caveats": [
            march_caveat("Mandelbox", 1.6, 1.0, 0.05),
            JACOBIAN_CAVEAT,
            shadow_caveat(max(passes * 2 // 5, 3), passes),
            REFINE_CAVEAT,
            "The group takes transformBoxSphereScaleGroupFast, a walker written for exactly this three-op "
            "group. The ratio is the cost of a specialised group, not of the general walker.",
        ],
    }


def mandelbulb(passes):
    """Mandelbulb, power 8, bailout 4, derivative bias 1.

    The stack is the Bulb Seed primitive (0.5 r ln r) under one Mandelbulb Step
    op repeated; the step carries dr' = n r^(n-1) dr + 1, so seed / dr is the
    formula's estimate, including its far-field cap.
    """
    key = f"mandelbulb-{passes}"
    ops = group([{"type": MANDELBULB_STEP, "strength": 8, "p1": 4, "axis": [0.2, -0.15, 0.35]}],
                name="Mandelbulb", passes=passes, mode="repeatOutput", key=key)
    return {
        "name": key,
        "base": "mandelbulb-stack-base.json",
        "title": f"Mandelbulb {passes}",
        "iterations": passes,
        "color_mapping": FLAT_COLOR,
        "a": {"fractal_type": "mandelbulb", "params": [8, 4, 1], "ops": []},
        "b": {"fractal_type": "constructionPrimitive", "params": [BULB_SEED, 1], "ops": ops},
        "note": f"Formula at {passes} iterations, power 8, against Bulb Seed + one Mandelbulb Step at {passes} passes.",
        "path": GENERAL_PATH,
        "caveats": [
            march_caveat("Mandelbulb", 1.1, 0.25, 0.005),
            JACOBIAN_CAVEAT,
            shadow_caveat(max((passes + 2) // 3, 2), passes),
            REFINE_CAVEAT,
        ],
    }


RECIPES = [menger(4), menger(6), menger(8), mandelbox(10, 2.8), mandelbulb(8)]

# Harness job fields shared by every pair (see MacBenchmarkHarness.BenchJobSpec).
# The warmup is long on purpose. The formulas draw a frame in about 2 ms, so
# 40 warmup frames are under a tenth of a second, and a job that starts right
# after the scene load's idle wait then runs its whole measurement before the
# CPU and GPU have come back up to speed: such jobs read 40 to 100% slow, at
# random. 800 frames is 1.5 to 2 s for a formula; no job read slow with it.
DEFAULTS = {
    "size": "1920x1080",
    "frames": 240,
    "warmup": 800,
    "png": True,
    "waitLiterals": True,
}


def authored_bubble(scene):
    """Whether the scene file switches the safety bubble on."""
    state = (scene.get("sceneState") or {}).get("safetyBubble") or {}
    return bool(state.get("enabled", scene.get("safetyBubbleEnabled", False)))


def main():
    pairs = []
    for recipe in RECIPES:
        base = json.load(open(BASES / recipe["base"]))
        entry = {"name": recipe["name"]}
        # Loading a scene applies its bubble only when the scene switches it
        # on. A scene that authors it off leaves the app's own bubble in place,
        # and the app starts with one enabled, so the fixture would be measured
        # with a bubble it does not have. Pin what the base authors.
        entry["job"] = {"qc": {"safetyBubbleEnabled": 1 if authored_bubble(base) else 0}}
        for side, label in (("a", "formula"), ("b", "transforms")):
            scene = copy.deepcopy(base)
            freeze(scene)
            set_view(scene, recipe.get("view"))
            if "color_mapping" in recipe:
                set_color_mapping(scene, recipe["color_mapping"])
            set_geometry(scene, iterations=recipe["iterations"], **recipe[side])
            scene["name"] = f"Pair {recipe['title']} {side.upper()} ({label})"
            scene["id"] = stable_id(f"{recipe['name']}/{side}")
            scene["tags"] = []
            file = f"{recipe['name']}-{side}-{label}.thresh"
            with open(FIXTURES / file, "w") as out:
                json.dump(scene, out, indent=1, sort_keys=True)
                out.write("\n")
            entry[side] = f"fixtures/{file}"
        entry["note"] = recipe["note"]
        entry["path"] = recipe["path"]
        entry["caveats"] = recipe["caveats"]
        # A pair that cannot be made to match stays in the report, marked.
        if recipe.get("equivalent") is False:
            entry["equivalent"] = False
            entry["reason"] = recipe.get("reason", "")
        pairs.append(entry)
    with open(HERE / "pairs.json", "w") as out:
        json.dump({"defaults": DEFAULTS, "pairs": pairs}, out, indent=1)
        out.write("\n")
    print(f"wrote {2 * len(pairs)} fixtures and pairs.json ({len(pairs)} pairs)")


if __name__ == "__main__":
    main()
