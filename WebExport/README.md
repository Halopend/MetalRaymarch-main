# Experimental web export

Exports a Threshold scene (`.thresh`) to a single three.js page.

    python3 thresh_to_three.py ../Threshold/Examples/Scenes/Crash_Course_AF781006.thresh -o out/Crash_Course.html

Only part of the engine is ported (Kleinian formula; Sphere Inversion, Coxeter, Tiling
and Offset Fold transforms; the Simple surface effect). The exporter stops with a list
of what a scene needs that is not ported yet.

`out/` is published to GitHub Pages by `.github/workflows/web-export-pages.yml`
on every push to `main`. Add new scenes to `out/index.html`.

## WebGPU (WGSL) export, experimental

    python3 thresh_to_wgsl.py ../Threshold/Examples/Scenes/Crash_Course.thresh            # -> out/webgpu/Crash_Course.html
    python3 thresh_to_wgsl.py SCENE.thresh -o /tmp/x.html --wgsl                           # also writes the two .wgsl files

Same coverage as the three.js exporter: it reuses `prepare()` from `thresh_to_three.py`
(scene checks, frame constants, music mappings, page config) and only the shader
language and the drawing code differ. Shaders: `template_scene.wgsl`, `template_post.wgsl`.
Page: `template_page_webgpu.html` (plain WebGPU; three.js is imported for vector maths only).
The UI and music engine in that page are a copy of `template_page.html`; keep the two in step.

Check the generated shaders with naga (`cargo install naga-cli`): `naga out.scene.wgsl`.
