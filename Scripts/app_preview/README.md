# App Store preview video (iPhone)

Builds the 29.5 s iPhone preview. Media stays local in `Sources/Marketing/Previews`
(gitignored); this folder holds only the tooling.

Full-screen scenes are rendered frame by frame by the app's own renderer on the
Mac, driven by the soundtrack. The slider and scene-list shots are recordings of
the real app in the iOS Simulator.

Needs ffmpeg and Python with numpy, scipy and Pillow.

1. In a separate clone, apply `video-harness.patch` (it adds `THRESHOLD_VIDEO_PLAN`
   to the benchmark harness; made against fbfa6c82) and build ThresholdMac in
   Release with `CODE_SIGNING_ALLOWED=NO`.
2. `(cd WORK && python3 .../soundtrack.py)` writes `track.wav` and `features.json`.
3. `shots.py WORK`, then `render.sh APP WORK/scenes.json` and `render.sh APP WORK/lines.json`.
4. Put `ui/slider.mov`, `ui/pick.mov` and `status.png` (status bar overlay) in WORK;
   the ones used so far are in `Sources/Marketing/Previews/rebuild`.
5. `end_card.py WORK/end.png`, `edit.sh WORK out.mp4`, `check.py out.mp4`.

Lessons:
- Custom-formula scenes (Clowning Around, Menger Sponge) run at a few FPS in the
  simulator, even once compiled. Render them; don't record them.
- Before recording the simulator, check Detail > Metrics shows about 60 FPS.
- Cut from the tap to the loaded scene: the "Compiling custom shader" label shows
  through the transition.
