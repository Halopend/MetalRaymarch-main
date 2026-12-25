# Verified engine

The first version of the engine described in [the specification](../Context/VERIFIED_ENGINE_SPEC.md). It stands apart from the app and shares no code with it.

```
swift test
swift run -c release engine-viewer          # a window to play in: orbit, sliders, frame time
swift run -c release engine-demo pictures   # stills and timings; `pictures` must exist
swift run -c release engine-demo shapes pictures   # the same for every flat-faced shape
```

| File | Holds |
|---|---|
| `Scene.swift` | What is edited: nodes with permanent IDs, placements, formulas, camera, light |
| `Compiler.swift` | Scene → shader source for exactly its nodes, and each node's numbers, merged on the CPU |
| `ShaderLibrary.swift` | Solved repeats and solids, shared camera and shadow rays, the geometry pass, and the separate look pass |
| `Renderer.swift` | Pipelines by source, buffers, one frame |
| `engine-viewer/` | A Mac window for development. Not shipped, so its text is not translated |

**What it does:** the union of solved repeats with cube symmetry (balls, cubes, octahedra, rhombic solids, in 3D or a slice of 4D or 5D), solved convex solids from their faces in any dimension, and custom distance formulas, with one light, hard shadows and a colour per node.

**What it does not do yet:** repeats with other symmetries, turned levels, intersecting and subtracting, curved maps, `.threshfx` files, locking, music, foveation and stereo.

Only structure compiles: the kinds of node, their order, dimension and level count. Moving, sizing, colouring and lighting rewrite a few hundred bytes.
