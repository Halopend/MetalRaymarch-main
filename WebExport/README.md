# Threshold's website

`out/` is the website, https://halopend.github.io/MetalRaymarch-main/. It goes live as soon as a change to it is in `dev`.

- `out/index.html`, `gallery.js`, `views.json`: the front page
- `out/experiments/`: the experiments
- `out/media/`: pictures and videos. `stills/` holds the gallery's, drawn by `tools/capture_stills.mjs`
- `out/404.html`: sends the addresses of pages that moved to their new place
- `web/`: the viewer and the WebGPU engine, a repository of their own, [Threshold-web](https://github.com/Halopend/Threshold-web).
  `out/vr`, `out/engine` and `out/experiments/webgpu.html` are links into it. Fetch it with `git submodule update --init`

To change the viewer or the WebGPU engine, commit and push in `web/` first, then commit the new pointer here.

To try the site: `python3 -m http.server -d out`, then open `http://localhost:8000/`. VR needs https or localhost.

## Experiments

Experiments are pages of their own in `out/experiments/`. Each has a card in the Experiments section of `out/index.html`,
with a 960 by 540 picture and a short silent video in `out/media/experiments/`, and is in the row of links at the top of
each experiment. `formula.html` plays ten formulas one step at a time, with the box and the sphere to drag; each entry in its `FORMULAS` holds the steps twice, in GLSL and in the page's script, and `MATH` holds them once more as the text on the cards, following the files in Threshold-engine's `Formulas`, and has to be changed with them. The "How was this made?" links on the home page, in the viewer and on the other experiments open it with a scene's current numbers in the address; `vr/made.js` writes that address and lists the formulas the page knows. Scenes with space transforms have no such link and are not on that page, since it does not show transforms. `stability-map.html` maps any
example scene or opened file: it reads them with `vr/`'s scene reader and wraps the formula from `vr/shader.js` (`distanceOf`),
with the formula's numbers live in `knob[]`, so a new formula needs no change there. It also has 3D maps of three
numbers at a time and a walker, which finds a morph between two scenes of one formula by comparing tiny pictures of small steps. The walker shows as a page of its own at `walk.html`, which
opens the same file. There, Save keyframe collects
spots by hand; the saved morph then has exactly those keyframes. `fly-through.html` is such a map of the Kleinian formula as a block of space, also in VR, with the formula written out in
its shader. After a change to `Kleinian.h`, change `de()` there too. Its scene list is a copy of the examples' numbers, not read from GitHub.

## The front page

**Movement in the hero.** The front page frames the viewer with `spin=`, which asks for movement. A scene whose file lets music move its formula's numbers sways those numbers, as the app would to a steady pretend song (`vr/sway.js`, after MusicReactiveEngine.swift); a scene with the app's Pulse on swells its colours and lets them go (the viewer shows Pulse everywhere); neither is turned as well. Every other scene turns slowly. In the viewer itself a scene stands as in silence.

**Something dark behind the hero's words.** A scene's entry in `out/views.json` is its view alone, or `{ "view": "…", "underlay": "side" }` for a scene too bright or busy to read the words over: dark at the words and clear to their right. It fades in for such a scene and away again for the next. `&underlay=side` in an address tries it on the scene that address names.

Saved views of the hero: `out/views.json` holds the view each scene opens on behind the headline,
by the scene's file (`"Scenes/Kettle_8FF3A67F.thresh": "x,y,z,w,size,x,y,z"`). With `?save` in the
front page's address there is a "Save this view" button: turn the scene, press it, and the view goes
into the address (`&view=…`) and the whole of `views.json`, with every view saved in that browser,
is copied to replace the file. A scene with a saved view does not turn by itself.

## Publishing

A joke kept out of the way: `?recursion` on the front page, or three quick presses on the app's icon in the hero, frames
the site inside itself as a browser window, four levels deep, each tinted so that it shows through less by the same
step. Only the last level draws a scene. Three more presses, or the address without `?recursion`, end it.


`out/` is published by `.github/workflows/web-export-pages.yml` on every push to `dev` that changes it.

The front page (`out/index.html` and `out/gallery.js`) uses the viewer's scene reader. The live scene is
`vr/?embed`, and the gallery is the examples folder, so a pushed scene needs no change here. The scenes offered
under the headline are named in `data-scenes`.

    node tools/capture_stills.mjs    # draw the missing gallery pictures into out/media/stills (needs Node + Playwright)

A gallery picture is named after its scene file's git hash. The page draws a picture itself for a scene that is
new or has changed, so running this is optional; it only spares visitors the work.
