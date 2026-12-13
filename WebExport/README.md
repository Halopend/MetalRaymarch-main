# Experimental web export

Exports a Threshold scene (`.thresh`) to a single three.js page.

    python3 thresh_to_three.py ../Threshold/Examples/Scenes/Crash_Course_AF781006.thresh -o out/Crash_Course.html

Only part of the engine is ported (Kleinian formula; Sphere Inversion, Coxeter, Tiling
and Offset Fold transforms; the Simple surface effect). The exporter stops with a list
of what a scene needs that is not ported yet.

`out/` is published to GitHub Pages by `.github/workflows/web-export-pages.yml`
on every push to `main`. Add new scenes to `out/index.html`.
