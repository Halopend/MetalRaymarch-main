# Verified engine

The engine described in [the specification](../Context/VERIFIED_ENGINE_SPEC.md). What was measured is in [the findings](../Context/VERIFIED_ENGINE_FINDINGS.md). It stands apart from the app and shares no code with it.

```
swift test
swift run -c release engine-viewer          # a window to play in: orbit, sliders, frame time
swift run -c release engine-demo pictures   # stills and timings; `pictures` must exist
swift run -c release engine-demo shapes pictures   # the same for every flat-faced shape
swift run -c release engine-demo polytopes pictures   # and for repeats on other polytopes
swift run -c release engine-demo formulas pictures   # and for every .threshfx distance formula
swift run -c release engine-demo levels pictures     # repeats with a colour for each level
swift run -c release engine-demo scenes pictures     # the app's Kleinian scenes
```

On Vision Pro or in its simulator: open `Sources/engine-viewer/Vision/EngineVision.xcodeproj` and run it.

| File | Holds |
|---|---|
| `Scene.swift` | What is edited: nodes with permanent IDs, placements, formulas, camera, light |
| `Polytope.swift` | Mirror groups, and repeats on their sites with turned and mixed levels |
| `FormulaFile.swift` | Reads `.threshfx` files: controls, helpers, and what is refused |
| `SceneFile.swift` | Reads the shape, its transforms and the view from the app's `.thresh` scenes |
| `Transform.swift` | The space transforms: folds, inversions, mirrors, repeats |
| `Compiler.swift` | Scene → shader source for exactly its nodes, and each node's numbers, merged on the CPU |
| `ShaderLibrary.swift` | Solved repeats and solids, shared camera and shadow rays, the geometry pass, and the separate look pass |
| `EyeView.swift` | Where an eye is and where its pixels look: a flat camera's, or a headset's |
| `Palette.swift` | A scene's own colours, lights, fog and grade |
| `Easing.swift` | Values that glide to a new setting |
| `FrameSmoothing.swift` | Pictures built on the ones before them, for smooth edges |
| `Standing.swift` | How a room stands in a scene, and hands that move it |
| `Renderer.swift` | Pipelines by source, buffers, one frame |
| `Formulas/` | The app's built-in fractals as files. Generated: run `Scripts/export_builtin_formulas.py` after changing one |
| `engine-viewer/` | A Mac window for development. Temporary and not shipped, so its text is not translated |
| `engine-viewer/Shared/` | What the Mac and headset viewers both show: frames a second and frame time (`FrameMeter.swift`) |
| `engine-viewer/Vision/` | The same for Vision Pro, and as temporary. The project is made from `project.yml` by `xcodegen` |

**What it does:** the union of solved repeats with cube symmetry (balls, cubes, octahedra, rhombic solids, in 3D or a slice of 4D or 5D), repeats on any regular polytope of 3D or 4D, with a different one, a turn and a shape for every level, solved convex solids from their faces in any dimension, and custom distance formulas, from `.threshfx` files or from code, with one light, hard shadows, a colour per node or for each level of a repeat, which can pulse, and room kept clear around the viewer. Any shape can go through a list of space transforms. Those made of mirrors and similarities can be solved too, for exact edges (`isExact`); marching them is faster. A finished scene can be locked: its values are compiled in. It opens the app's `.thresh` scenes with their colours and lights, and says what of the shape it leaves out.

**What it does not do yet:** intersecting and subtracting, the app's other transforms (twist, bend, ripple, Möbius and so on), glow and surface effects, reusing rays between frames, and music.

Only structure compiles: the kinds of node, their order, dimension and level count. Moving, sizing, colouring and lighting rewrite a few hundred bytes.
