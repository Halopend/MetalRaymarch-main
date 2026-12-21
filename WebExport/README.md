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

## The GitHub Pages site

`out/` is published by `.github/workflows/web-export-pages.yml` on every push to `main`.

    python3 build_site.py            # re-export every scene in site.json, rewrite the list in out/index.html
    python3 build_site.py --thumbs   # also capture out/media/scenes/*.jpg (needs Node + Playwright)

To add a scene, add an entry to `site.json` (slug, scene path, blurb, optional title and
spin) and run `build_site.py --thumbs`. The rest of `out/index.html` (hero, app screenshots
in `out/media/app/`, copy) is edited by hand; only the block between the
`scenes:begin` / `scenes:end` comments is generated.

## WebGPU (WGSL) export, experimental

    python3 thresh_to_wgsl.py ../Threshold/Examples/Scenes/Crash_Course.thresh            # -> out/webgpu/Crash_Course.html
    python3 thresh_to_wgsl.py SCENE.thresh -o /tmp/x.html --wgsl                           # also writes the two .wgsl files

Same coverage as the three.js exporter: it reuses `prepare()` from `thresh_to_three.py`
(scene checks, frame constants, music mappings, page config) and only the shader
language and the drawing code differ. Shaders: `template_scene.wgsl`, `template_post.wgsl`.
Page: `template_page_webgpu.html` (plain WebGPU; three.js is imported for vector maths only).
It loads the same shared viewer as the three.js pages (`out/viewer/webgpu.js`). Not on the gallery for now.

Check the generated shaders with naga (`cargo install naga-cli`): `naga out.scene.wgsl`.
