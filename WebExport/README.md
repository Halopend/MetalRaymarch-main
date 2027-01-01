# Experimental web export

Exports a Threshold scene (`.thresh`) to a three.js page.

    python3 thresh_to_three.py ../Threshold/Examples/Scenes/Crash_Course.thresh -o out/Crash_Course.html
    python3 thresh_to_three.py SCENE.thresh --spin 0.2      # auto-rotate on load (radians a second)

Only part of the engine is ported (Kleinian formula; Sphere Inversion, Scale Repeat,
Coxeter, Tiling and Offset Fold transforms; infinite zoom on a leading Scale Repeat;
the Simple surface effect). The exporter stops with a list
of what a scene needs that is not ported yet.

## Scene pages and the shared viewer

A scene page holds only its two shaders and a JSON config. Everything else is the
shared viewer in `out/viewer/`:

- `core.js`: panel and sliders, music engine, camera controls and auto-rotate, frame loop, benchmark
- `webgl.js`: the three.js drawing backend (`webgpu.js` is the same for the WebGPU pages)
- `viewer.css`: panel and HUD styles

Edit those files and reload any scene page: no re-export needed. A page written outside
`out/` gets a copy of the viewer beside it. Page options: `?embed` (canvas only),
`?still`, `?scale=0.5`, `?spin=0.3` / `?spin=0`, `?zoom=0`, `?panel=closed`.

## WebXR variant (Vision Pro, Quest), experimental

    python3 thresh_to_three.py SCENE.thresh --xr          # -> out/xr/Scene.html

The same page on `out/viewer/webxr.js`: an **Enter VR** button opens an `immersive-vr`
session and raymarches the scene once per eye, from that eye's pose and off-axis
projection, into a reduced-size target that the post pass upscales into the XR layer.
Your head at the start of the session is the app's camera (0, 0, 3), so the model sits
about 3 m in front of you. The page is hidden in a headset, so a panel just left of where you look
(`out/viewer/xr-panel.js`) mirrors its controls: Play/Pause, Reset, Exit VR, music amount,
auto-rotate, infinite zoom and the formula sliders, plus VR resolution; Recenter brings it
back in front of you. Look at a control and pinch; on a
slider, the value follows your hand until you let go. Pinch anywhere else and drag to turn
the model; pinch with both hands and pull apart / together to move into / out of it. `build_site.py` writes an XR page for every
gallery scene (not linked from the gallery).

WebXR only runs in a secure context: open the page over https (the Pages site), not a
LAN http address. Page options, besides the ones above: `?units=1` (model units per
metre), `?xrscale=0.5` (fixed per-eye render scale; by default it starts at 0.5 and adapts to
hold the headset's frame rate, up to 1; the panel's Quality section sets it in the headset), `?xrfb=1` (XR framebuffer scale factor),
`?xrtest` (no fractal: left eye red, right eye green, to check drawing reaches the headset).
After a session the page shows a short report (frames, poses, layer and viewports, errors).

## The scene reader, in the browser and in VR

`out/vr/` shows every scene in `Threshold/Examples`, without an export. The page asks GitHub
what is in that folder on `main`, so a scene is there once it is pushed. It reads the scene file and
the `.threshfx` files the scene uses, turns their Metal into GLSL in the page, and draws with WebGL 2.
It does not use three.js, and no code names a scene.

- `repo.js`: finds the files. `?ref=BRANCH` reads another branch, tag or commit
- `scene-file.js`, `effect-file.js`: read a scene and an effect, as the verified engine does
- `metal.js`: translates Metal to GLSL
- `shader.js`: writes a scene's shaders, after the engine's `Compiler.swift` and `ShaderLibrary.swift`
- `still.js`: one picture of a scene, for the gallery
- `renderer.js`: the passes. `page.js`, `xr.js`, `xr-panel.js`: the page and the headset
- `engine-metal.js`: the engine's own Metal for transforms and effect inputs. Generated; after the engine changes, run
  `python3 tools/copy_engine_metal.py` (`--check` only says whether it is up to date)

`?embed` shows only the picture, for a page that frames it, and `?spin=0.1` turns the scene by itself until it is touched.

Drag turns the scene, and scroll or pinch resizes it. In a headset, pinch or hold the trigger and move to turn it, use
both hands to resize it, and pinch once away from the menu to hide or show the menu. The menu's Detail row sets how sharp
the picture is: Auto keeps the headset's frame rate, and − and + set it by hand.

Where the headset follows the fingers (the page asks for `hand-tracking`), a middle finger pinched to its thumb and
moved changes the formula, as in the app: the left hand moves the formula's "… Min X, Y, Z" and the right hand its
"… Max X, Y, Z". That is the Kleinian's Fold Min and Fold Max. Those numbers reach the shader each frame (`held0`,
`held1`); every other number is still written into it. Resizing with both hands goes around the place between the
two pinches, and Reset puts the numbers back.

Ways of drawing that are still being compared have testing addresses of their own, each named for the drawing
interface it uses. `out/vr/testing.html` lists them. `out/vr/webgl2/` is the same viewer with switches in its address
(`?foveate=1`, `?flat=1`, `?steps=200`, `?smooth=0`, `?detail=0.5`) that act in VR. The published page, `out/vr/`,
takes none of them. The VR menu shows the frame time beside Detail, so two addresses can be compared on a headset.

Experiments are pages of their own in `out/experiments/`. Each has a card in the Experiments section of `out/index.html`,
with a 960 by 540 picture and a short silent video in `out/media/experiments/`, and is in the row of links at the top of
each experiment. `formula.html` plays ten formulas one step at a time, with the box and the sphere to drag; each entry in its `FORMULAS` holds the steps twice, in GLSL and in the page's script, and `MATH` holds them once more as the text on the cards, following the files in Threshold-engine's `Formulas`, and has to be changed with them. The "How was this made?" links on the home page, in the viewer and on the other experiments open it with a scene's current numbers in the address; `vr/made.js` writes that address and lists the formulas the page knows. Scenes with space transforms have no such link and are not on that page, since it does not show transforms. `stability-map.html` maps any
example scene or opened file: it reads them with `vr/`'s scene reader and wraps the formula from `vr/shader.js` (`distanceOf`),
with the formula's numbers live in `knob[]`, so a new formula needs no change there. It also has 3D maps of three
numbers at a time and a walker, which finds a morph between two scenes of one formula by comparing tiny pictures of small steps. The walker shows as a page of its own at `walk.html`, which
opens the same file. There, Save keyframe collects
spots by hand; the saved morph then has exactly those keyframes. `fly-through.html` is such a map of the Kleinian formula as a block of space, also in VR, with the formula written out in
its shader. After a change to `Kleinian.h`, change `de()` there too. Its scene list is a copy of the examples' numbers, not read from GitHub.

A testing page also takes changes to a scene's own settings (`out/vr/overrides.js`: `steps=`, `hit=`, `iterations=`,
`colors=`, `transforms=0`, `shadows=0`, `ao=0`, `glow=0`, `fog=0`, `filter=0`), and on a flat screen it says under the
picture how long one picture takes at full detail. `testing.html` has a set of links that open Balanced with each one.

`out/vr/fragments/` is an engine of its own for WebGL 2. `shader.js` puts each scene's shader together from
fragments (space, march, light, finish), and `fragments/renderer.js` runs it on every second pixel each way, fills the gaps
whose four neighbours agree, and follows rays only in the others, which a depth buffer marks. `fragments/steady.js` chooses
Detail in VR by counting late frames instead of averaging them.
Its page fills the window and has a Full screen button, and the same templates draw on the flat screen and in VR. The settings of a testing page
(`overrides.js`) also go behind the scene's own address there, `fragments/#Scenes/Kettle_8FF3A67F.thresh&steps=88&glow=0`; changing one puts the
shader together again without loading the page again, and they stay when another scene is picked. On the flat screen it always draws every pixel, also while the scene moves, unless `detail=0.5` or the like says otherwise.

`out/vr/webgpu/` draws the same passes with WebGPU (`webgpu/renderer.js`). `webgpu/wgsl.js` turns the GLSL that
`shader.js` writes into WGSL in the page, with naga, the wgpu project's shader translator. `webgpu/glsl-to-wgsl.wasm`
is naga's GLSL reader and WGSL writer, built from `tools/glsl-to-wgsl`:

```sh
rustup target add wasm32-unknown-unknown
cd WebExport/tools/glsl-to-wgsl && cargo build --release --target wasm32-unknown-unknown
cp target/wasm32-unknown-unknown/release/glsl_to_wgsl.wasm ../../out/vr/webgpu/glsl-to-wgsl.wasm
```

In VR it asks the session for the `webgpu` feature and draws through `XRGPUBinding`.

Animations (`.threshanim`) in the examples folder are listed with the scenes and play on both
stacks, flat and in a headset. The way from one keyframe to the next is one shader: the two
keyframes' shaders with `mix(a, b, morph)` written wherever a number differs (`out/vr/blend.js`),
so shapes, colors, glow and fog all move together and nothing switches half way. Timing, easing,
looping and ping-pong follow the app (`out/vr/animation-file.js`). Followed in straight pieces:
the Smooth (Spline) path. A testing page takes `?at=2.5` to hold an animation half way between
its third and fourth keyframes.


**Movement in the hero.** The front page frames the viewer with `spin=`, which asks for movement. A scene whose file lets music move its formula's numbers sways those numbers, as the app would to a steady pretend song (`vr/sway.js`, after MusicReactiveEngine.swift); a scene with the app's Pulse on swells its colours and lets them go (the viewer shows Pulse everywhere); neither is turned as well. Every other scene turns slowly. In the viewer itself a scene stands as in silence.

**Something dark behind the hero's words.** A scene's entry in `out/views.json` is its view alone, or `{ "view": "…", "underlay": "side" }` for a scene too bright or busy to read the words over: dark at the words and clear to their right. It fades in for such a scene and away again for the next. `&underlay=side` in an address tries it on the scene that address names.

Saved views of the hero: `out/views.json` holds the view each scene opens on behind the headline,
by the scene's file (`"Scenes/Kettle_8FF3A67F.thresh": "x,y,z,w,size,x,y,z"`). With `?save` in the
front page's address there is a "Save this view" button: turn the scene, press it, and the view goes
into the address (`&view=…`) and the whole of `views.json`, with every view saved in that browser,
is copied to replace the file. A scene with a saved view does not turn by itself.

Not there: music, Linear Rail motion, added objects, and the
Difference of Gaussians outline. The page says what a scene has that it does not show.
To try it locally: `python3 -m http.server -d out`, then open `http://localhost:8000/vr/`. VR needs https or localhost.

`out/vr/performance.html` is the performance test. It runs one scene (A Space Ring Odyssey unless another is chosen)
on `webgl2/` and then `webgpu/` with `?perf=1`, which draws every frame at the screen's own resolution and full detail,
waits for the graphics device to finish each one, and reports pictures a second and the time to draw one. In VR,
`?perf=1` holds Detail at 100%. `?seconds=N` on the test page sets how long each stack runs, and any other switch in
its address goes to both stacks. Its Enter VR buttons run one stack each in a headset (WebGL 2 without edge smoothing,
to match WebGPU) and list each session when it ends.

`out/vr/browsers.html` is the browser check, for any phone or computer. It draws the scenes with WebGL 2 and WebGPU,
compares each picture with `out/vr/browsers-pictures.json`, times it at 1280 by 720, and offers the results to copy. It
sends nothing. `node tools/check_browsers.mjs chromium firefox Safari --scenes all` runs it in browsers on this computer.
After a change to how scenes look, or to a scene, write the pictures down again with
`node tools/check_browsers.mjs chromium --scenes all --stack webgl2 --time 0 --keep`. The workflow "Web viewer in other
browsers", started by hand, draws every scene in Chrome, Edge and Firefox on Windows and in Firefox on Linux. Its
machines have no graphics card, so it shows whether the formulas build and draw correctly there, not how fast.

The two stacks are kept doing the same work, so that a test compares the stacks and nothing else: the passes come
from one `shader.js`, and the headset's pacing, sharp middle and other switches from one `xr.js`. A speed-up goes into
both renderers in the same change. One difference cannot be closed: in VR a WebGL 2 layer has the browser's edge
smoothing unless `?smooth=0` asks otherwise, and a WebGPU layer never has it.

## The WebGPU engine, experimental

`out/engine/` is an engine of its own for WebGPU, beside the viewer in `out/vr/`. Its page is the experiment
`out/experiments/webgpu.html`, which the home page does not link to. The old address, `controls.html`, forwards to it. It has no WebGL 2 version. `engine.js` is the module and knows nothing of the page; `stages.js` writes its compute stages, in the order of
Threshold-engine's (clear, march, nearby, look); `controls.js` lists the Mac app's tabs, names and ranges; `page.js` is the page.

It shares the viewer's readers, `shader.js`'s distance function, and the translator to WGSL. What most sliders
move is read from buffers, so moving one compiles nothing. Iterations and the switches compile, and so do the lights of a scene
with a surface effect, but then only the look. A stage with nothing new to do does not run: a change of colour does not march
again. Detail > Metrics shows the time of each stage. A control changes the scene's file, which is then read again.

While the view moves, only the pixels that need it are followed: every second one each way, and then those whose four neighbours
differ. `between` in `engine.js` lists them, and the graphics device starts as much work as the list is long (indirect dispatch). The
law is the one of `vr/fragments/`. What is thinner than two pixels can be missing, so once the view rests every pixel is followed.
Over 42 heavier scenes it took 0.71 times as long as following every pixel (M1 Pro, 1280×720).

The small readout in the corner says how many pictures a second were finished, the time one took the graphics device, and its size,
which a drag lowers to keep the rate. A picture at rest is not drawn again, so then it says the time and size of a full one.

Where the browser can show WebGPU in VR (`XRGPUBinding`, and a headset that takes an immersive session: Safari on visionOS 26.2 and later),
the page has an Enter VR button and loads `headset.js`. Elsewhere neither is there. The session, the hands and the menu are the
viewer's, and each eye is drawn by this engine, as while the view moves. Tried only with a pretend headset so far.

The colours, the light and the grading are written once, in `vr/look.js`, for the viewer and for this engine. The viewer writes the
numbers into its shader, and the engine reads them from a buffer.

A picture that stands still is averaged over 16 frames, each with its rays at another place in their pixels, before the scene's
filters. While something moves there is one frame. Where two passes of a formula come equally near an orbit trap, the earlier one
gives the colour (`TIES` in `stages.js`): rounding used to pick between them, and a sharpening Convolution made grain of it.

Not there yet: Input, View, the controls of transforms and primitives, the layers of Grading, animations, VR.

What was measured on an M1 Pro: naga writes every `for` as an endless loop with its test inside. Metal's compiler then does not
unroll it, and the same rays cost up to twice as much. `vr/webgpu/loops.js` writes the loops back with a plain start and end, for
both WebGPU pages. Over 42 heavier scenes at 1280×720 the engine took 1.16 times as long as the WebGL 2 viewer before and 0.98 times
after. Bounds checks, compute stages against drawing, and the browser's relaxed math were each tried alone and cost next to nothing.
A number that a formula counts with is therefore written into the shader, and moving it compiles. Writing the others in gained nothing.
Handing idle slots new rays (subgroups and a shared counter) gained a quarter in Pastel and Pseudo Knightyan and nothing in most scenes.
Neither did following rays in rounds with the unfinished ones packed together, nor other block sizes than 16 and 4.

## The GitHub Pages site

A joke kept out of the way: `?recursion` on the front page, or three quick presses on the app's icon in the hero, frames
the site inside itself as a browser window, four levels deep, each tinted so that it shows through less by the same
step. Only the last level draws a scene. Three more presses, or the address without `?recursion`, end it.


`out/` is published by `.github/workflows/web-export-pages.yml` on every push to `main`.

The front page (`out/index.html` and `out/gallery.js`) uses the scene reader above. The live scene is
`vr/?embed`, and the gallery is the examples folder, so a pushed scene needs no change here. The scenes offered
under the headline are named in `data-scenes`.

    node tools/capture_stills.mjs    # draw the missing gallery pictures into out/media/stills (needs Node + Playwright)

A gallery picture is named after its scene file's git hash. The page draws a picture itself for a scene that is
new or has changed, so running this is optional; it only spares visitors the work.

The older three.js pages are still there but not linked: `python3 build_site.py` exports the scenes in `site.json` again,
and `--thumbs` captures `out/media/scenes/*.jpg`.

## WebGPU (WGSL) export, experimental

    python3 thresh_to_wgsl.py ../Threshold/Examples/Scenes/Crash_Course.thresh            # -> out/webgpu/Crash_Course.html
    python3 thresh_to_wgsl.py SCENE.thresh -o /tmp/x.html --wgsl                           # also writes the two .wgsl files

Same coverage as the three.js exporter: it reuses `prepare()` from `thresh_to_three.py`
(scene checks, frame constants, music mappings, page config) and only the shader
language and the drawing code differ. Shaders: `template_scene.wgsl`, `template_post.wgsl`.
Page: `template_page_webgpu.html` (plain WebGPU; three.js is imported for vector maths only).
It loads the same shared viewer as the three.js pages (`out/viewer/webgpu.js`). Not on the gallery for now.

Check the generated shaders with naga (`cargo install naga-cli`): `naga out.scene.wgsl`.
