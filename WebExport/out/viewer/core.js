// Threshold web viewer: everything an exported scene page does except drawing.
//
// An exported page holds only what is specific to its scene: the two shaders and
// a JSON config. It loads one backend (webgl.js or webgpu.js), and the backend
// calls run() here with a factory for its drawing code. This module owns the
// panel and sliders, the music-reactive engine, camera controls, the frame loop
// and the benchmark, so editing it changes every exported page at once.
//
// Backend contract: createBackend({ $, fail, config, sceneUniforms }) resolves to
//   { canvas,                            // the element to draw into (already in the page)
//     draw({ width, height, targetWidth, targetHeight }),   // one frame from sceneUniforms
//     finish(),                          // wait for the GPU (sync or a promise), for timings
//     compile() }                        // optional: build programs before the first frame
// The backend also gets `xr`, an object core.js fills in once it is running, for a
// backend that draws its own frames (webxr.js): advance(dt), eye(view, w, h) sets the
// uniforms for one XRView and returns its size, enter()/exit(), and model input.
//
// Query parameters: ?still (start paused), ?scale=0.5 (render scale), ?dpr=1,
// ?embed (canvas only, for iframes and captures), ?panel=closed,
// ?spin=0.2 (auto-rotate at that many radians a second; ?spin=0 turns it off),
// ?zoom=0 (start with infinite zoom off, for scenes that have it).
import * as THREE from 'three';

const PANEL_HTML = `
  <div class="row">
    <button id="play" type="button">Pause</button>
    <label class="file">Audio…<input id="file" type="file" accept="audio/*"></label>
    <button id="reset" type="button">Reset</button>
    <button id="fold" type="button" aria-label="Collapse panel" style="margin-left:auto">–</button>
  </div>
  <div class="meters" aria-hidden="true"><i id="m0"></i><i id="m1"></i><i id="m2"></i><i id="m3"></i></div>
  <div class="row" id="source">Driving: built-in beat</div>
  <div class="slider"><label for="amount">Music</label><input id="amount" type="range" min="0" max="1.5" step="0.01"><output id="amountOut"></output></div>
  <h2>View</h2>
  <div class="row"><label><input id="spinOn" type="checkbox"> auto-rotate</label></div>
  <div class="slider"><label for="spin">Rotate</label><input id="spin" type="range" min="-1" max="1" step="0.01"><output id="spinOut"></output></div>
  <div id="zoomRows" hidden>
    <div class="row"><label><input id="zoomOn" type="checkbox"> infinite zoom</label></div>
    <div class="slider"><label for="zoomRate">Zoom</label><input id="zoomRate" type="range" min="-1.5" max="1.5" step="0.01"><output id="zoomRateOut"></output></div>
  </div>
  <h2>Formula</h2>
  <div id="sliders"></div>
  <h2>Quality</h2>
  <div class="slider"><label for="scale">Scale</label><input id="scale" type="range" min="0.2" max="1" step="0.01"><output id="scaleOut"></output></div>
  <div class="row"><label><input id="auto" type="checkbox"> hold frame rate</label></div>
  <div class="row"><button id="bench" type="button">Benchmark at 100%</button></div>
  <div class="row" id="benchOut" style="white-space: pre-line"></div>`;

function buildPage(embed) {
  const add = (tag, id, html) => {
    const el = document.createElement(tag);
    el.id = id;
    if (html) el.innerHTML = html;
    document.body.append(el);
    return el;
  };
  add('div', 'hud');
  add('div', 'panel', PANEL_HTML);
  // Back to the gallery that ships with the viewer. Coming from it, step back in
  // history so the gallery keeps its scroll position.
  const home = add('a', 'home');
  const gallery = new URL('../', import.meta.url);
  home.href = gallery.href;
  home.textContent = '← Back';
  home.setAttribute('aria-label', 'Back to all scenes');
  home.addEventListener('click', (e) => {
    let fromGallery = false;
    try { fromGallery = !!document.referrer && new URL(document.referrer).pathname.startsWith(gallery.pathname); } catch {}
    if (fromGallery && history.length > 1) { e.preventDefault(); history.back(); }
  });
  document.addEventListener('keydown', (e) => { if (e.key === 'Escape' && !e.defaultPrevented) home.click(); });
  add('div', 'error');
  if (embed) document.body.classList.add('embed');
}

export async function run(createBackend) {
  const query = new URLSearchParams(location.search);
  const embed = query.has('embed');
  buildPage(embed);
  const $ = (id) => document.getElementById(id);
  const fail = (text) => { $('error').style.display = 'block'; $('error').textContent = text; window.__error = text; };
  const clamp = (x, lo, hi) => Math.min(hi, Math.max(lo, x));
  // On a phone the panel would cover the scene, so it starts folded there.
  if (query.get('panel') === 'closed' || (query.get('panel') !== 'open' && innerWidth < 600)) { $('panel').classList.add('closed'); $('fold').textContent = '+'; }

  let config;
  try {
    config = JSON.parse($('scene-config').textContent);
  } catch (error) {
    fail('The page has no readable scene config.\n\n' + error);
    return;
  }
  config.coxSlots = config.coxSlots || {};

  const sceneUniforms = {
    uCamPos: { value: new THREE.Vector3() }, uRayBasis: { value: new THREE.Matrix3() },
    uTargetSize: { value: new THREE.Vector2(1, 1) }, uTime: { value: 0 },
    uConeScale: { value: 0 }, uEpsScale: { value: 1 }, uMaxDist: { value: 12 },
    uBubbleR: { value: 0 }, uBubbleK: { value: 0 },
    uFp: { value: config.formulaParams.slice() }, uGradOffset: { value: config.gradientOffset },
  };
  for (const slot of Object.keys(config.coxAngles)) sceneUniforms['uCox' + slot] = { value: new THREE.Vector2(1, 0) };
  // Infinite zoom (config.zoom): the leading Scale Repeat's phase, a fraction of one octave.
  if (config.zoom) sceneUniforms.uZoomPhase = { value: config.zoom.phase };

  const xr = { presenting: false };
  let gfx;
  try {
    gfx = await createBackend({ $, fail, config, sceneUniforms, xr });
  } catch (error) {
    if (!window.__error) fail(String(error && error.stack || error));
    return;
  }
  const canvas = gfx.canvas;
  document.body.insertBefore(canvas, document.body.firstChild);

  // ── State ────────────────────────────────────────────────────────────────
  // View: the app moves the model, the camera stays at (0, 0, 3).
  const view = {};
  const base = {};      // authored values; music offsets are added on top
  function resetState() {
    view.position = new THREE.Vector3(...config.position);
    view.rotation = new THREE.Quaternion(...config.rotation).normalize();
    view.scale = config.scale; view.detailScale = config.detailScale;
    base.fp = config.formulaParams.slice();
    base.bubble = config.bubbleRadius;
    base.grad = config.gradientOffset;
    base.cox = { ...config.coxAngles };
  }
  resetState();
  const authoredScale = Number(query.get('scale')) || config.renderScale;
  let renderScale = authoredScale;
  const pixelRatio = Math.min(window.devicePixelRatio || 1, Number(query.get('dpr')) || 2);
  const TAN_HALF_FOV = Math.tan(Math.PI / 6);
  let dirty = true;
  let playing = !query.has('still') && !matchMedia('(prefers-reduced-motion: reduce)').matches;
  let visible = true;
  // Auto-rotate: a turntable about the model's vertical axis, in radians a second.
  // The exporter's --spin sets the scene's default (config.spin).
  const authoredSpin = query.has('spin') ? Number(query.get('spin')) || 0 : (config.spin || 0);
  let spinSpeed = authoredSpin || 0.15, spinOn = authoredSpin !== 0;
  // Infinite zoom: positive dives in, negative pulls out (log-units a second, as in the app).
  const zoomCfg = config.zoom;
  let zoomRate = zoomCfg ? zoomCfg.rate : 0, zoomOn = !!zoomCfg && query.get('zoom') !== '0';
  function stepZoom(dt) {
    const u = sceneUniforms.uZoomPhase;
    const phase = u.value + zoomRate * dt / zoomCfg.logScale;
    u.value = phase - Math.floor(phase);
  }    // off-screen (a scrolled-away iframe, a hidden tab) draws nothing

  // ── Music-reactive engine (port of MusicReactiveEngine.process) ──────────
  const music = config.audio;
  music.amount *= config.musicScale;   // exporter's --music: how hard the scene's mappings are driven on the web
  const damped = { bass: 0, mid: 0, treble: 0, overall: 0, composite: 0 };
  const mapState = music.mappings.map(() => ({ phase: 0, decay: 0, drift: 0, lfo: 0, smooth: 0 }));
  const levels = { bass: 0, mid: 0, treble: 0, beat: 0 };
  let analyser = null, spectrum = null, sampleRate = 44100, bassAverage = 0, clock = 0;

  // Stand-in for music when no file is playing: a 112 bpm kick with slow swells.
  function builtInBeat(t) {
    const beat = (t * 112 / 60) % 1;
    const kick = Math.exp(-7 * beat);
    const swell = 0.6 + 0.4 * Math.sin(t * 0.11);
    levels.bass = clamp(0.06 + 0.4 * kick * swell, 0, 1);
    levels.mid = clamp(0.1 + 0.05 * Math.sin(t * 0.23) + 0.03 * Math.sin(t * 0.61 + 1.0), 0, 1);
    levels.treble = clamp(0.08 + 0.04 * Math.sin(t * 0.37 + 2.0) + 0.1 * Math.exp(-9 * ((beat + 0.5) % 1)), 0, 1);
    levels.beat = beat < 0.08 ? swell : 0;
  }
  function fileLevels() {
    analyser.getByteFrequencyData(spectrum);
    const hz = sampleRate / analyser.fftSize;
    const band = (lo, hi) => {
      let sum = 0, n = 0;
      for (let i = Math.max(1, Math.floor(lo / hz)); i < Math.min(spectrum.length, Math.ceil(hi / hz)); i++) { sum += spectrum[i]; n++; }
      return n ? sum / n / 255 : 0;
    };
    levels.bass = clamp(band(30, 200) * 0.6, 0, 1);
    levels.mid = clamp(band(200, 3000) * 0.35, 0, 1);
    levels.treble = clamp(band(3000, 12000) * 0.5, 0, 1);
    levels.beat = clamp((levels.bass - bassAverage) * 4, 0, 1);
    bassAverage += (levels.bass - bassAverage) * 0.08;
  }
  function stepMusic(dt) {
    clock += dt;
    if (analyser) fileLevels(); else builtInBeat(clock);
    const d = music.damping;
    const motion = d <= 1 ? 1 - 0.85 * d : d <= 3 ? 0.15 - 0.05 * (d - 1) : 0.15 / d;
    const follow = (key, value) => {
      damped[key] = d > 0.001 ? damped[key] + (value - damped[key]) * (1 - Math.exp(-dt / (0.02 + d * 0.5))) : value;
      return damped[key];
    };
    const bass = follow('bass', clamp(levels.bass * music.sensitivity[0], 0, 1));
    const mid = follow('mid', clamp(levels.mid * music.sensitivity[1], 0, 1));
    const treble = follow('treble', clamp(levels.treble * music.sensitivity[2], 0, 1));
    const overall = follow('overall', (levels.bass + levels.mid + levels.treble) / 3);
    const beat = Math.min(1, clamp(levels.beat * music.sensitivity[3], 0, 1) * (0.5 + 1.5 * music.beatPunch));
    const drive = follow('composite', Math.min(1, (bass * 0.55 + mid * 0.30 + treble * 0.15) * 0.9));
    const sources = { bass, mid, treble, beat, overall, composite: drive };
    [bass, mid, treble, beat].forEach((v, i) => { $('m' + i).style.height = (4 + v * 96) + '%'; });

    const fp = base.fp.slice();
    let bubble = base.bubble, grad = base.grad;
    const cox = { ...base.cox };
    music.mappings.forEach((m, i) => {
      const s = mapState[i];
      const source = clamp(sources[m.source] * m.inputScale + m.inputOffset, 0, 1);
      const maxDeviation = m.target.span * 0.15 * m.absAmount * music.amount;
      let delta;
      if (m.curve === 'sinusoidal') {
        s.phase = (s.phase + (2 + source * 4) * motion * dt) % 1;
        delta = Math.sin(s.phase * 2 * Math.PI) * source * maxDeviation * m.sign;
      } else if (m.curve === 'pulse') {
        s.decay = Math.max(source * source, s.decay * Math.exp(-6 * motion * dt));
        delta = s.decay * maxDeviation * m.sign;
      } else if (m.curve === 'drift') {
        s.drift += (source * maxDeviation * m.sign - s.drift) * Math.min(1, dt / (2.0 / Math.max(0.15, motion)));
        delta = s.drift;
      } else {                                   // hybrid
        s.drift += (source * maxDeviation * m.sign - s.drift) * Math.min(1, dt / (2.4 / Math.max(0.15, motion)));
        s.phase = (s.phase + (6 + source * 8 + m.combo * 4) * motion * dt) % 1;
        const vibration = Math.sin(s.phase * 2 * Math.PI) * maxDeviation * source * (0.08 + 0.35 * m.combo) * m.sign;
        delta = clamp(s.drift + vibration, -maxDeviation * 1.2, maxDeviation * 1.2);
      }
      if (m.lfo.enabled) {
        s.lfo = (s.lfo + m.lfo.frequency * dt) % 1;
        const p = s.lfo;
        const wave = { sine: Math.sin(p * 2 * Math.PI), triangle: p < 0.5 ? 4 * p - 1 : 3 - 4 * p,
                       square: p < 0.5 ? 1 : -1, sawtooth: 2 * p - 1 }[m.lfo.shape] ?? 0;
        delta += wave * m.lfo.amplitude * maxDeviation;
      }
      const t = m.target;
      if (t.kind === 'cox') {                    // transform fields skip the smoothing layer
        cox[t.slot] = clamp(cox[t.slot] + delta, t.lo, t.hi);
        return;
      }
      s.smooth += (delta - s.smooth) * (1 - Math.exp(-dt / m.smoothing));
      if (t.kind === 'fp') fp[t.index] += s.smooth;
      else if (t.kind === 'bubble') bubble = clamp(bubble + s.smooth, t.lo, t.hi);
      else if (t.kind === 'grad') grad += s.smooth;
    });
    return { fp, bubble, grad, cox };
  }

  function applyLive(live) {
    sceneUniforms.uFp.value = live.fp;
    sceneUniforms.uGradOffset.value = live.grad;
    for (const slot of Object.keys(live.cox)) sceneUniforms['uCox' + slot].value.set(Math.cos(live.cox[slot]), Math.sin(live.cox[slot]));
    return live.bubble;
  }
  const applyBase = () => applyLive({ fp: base.fp, bubble: base.bubble, grad: base.grad, cox: base.cox });
  let liveBubble = applyBase();

  // `eye` (WebXR only): { position, orientation, projection } of one XRView in the
  // 'local' reference space, metres. Its origin is the app's camera, (0, 0, 3), and
  // one metre is xrUnits model-view units.
  function updateUniforms(width, height, eye) {
    const effectiveScale = view.scale * view.detailScale;
    const inverse = view.rotation.clone().invert();
    const camera = new THREE.Vector3(0, 0, 3);
    let tanHalfY = TAN_HALF_FOV;
    if (eye) {
      camera.add(new THREE.Vector3(eye.position.x, eye.position.y, eye.position.z).multiplyScalar(xrUnits));
      // Eye-space ray for an NDC point of an off-axis projection: ((ndc + P8) / P0, (ndc + P9) / P5, -1).
      const P = eye.projection, look = new THREE.Quaternion(eye.orientation.x, eye.orientation.y, eye.orientation.z, eye.orientation.w);
      const toModel = inverse.clone().multiply(look);
      const x = new THREE.Vector3(1 / P[0], 0, 0).applyQuaternion(toModel);
      const y = new THREE.Vector3(0, 1 / P[5], 0).applyQuaternion(toModel);
      const z = new THREE.Vector3(P[8] / P[0], P[9] / P[5], -1).applyQuaternion(toModel);
      sceneUniforms.uRayBasis.value.set(x.x, y.x, z.x, x.y, y.y, z.y, x.z, y.z, z.z);
      tanHalfY = 1 / P[5];
    } else {
      const x = new THREE.Vector3(TAN_HALF_FOV * width / height, 0, 0).applyQuaternion(inverse);
      const y = new THREE.Vector3(0, TAN_HALF_FOV, 0).applyQuaternion(inverse);
      const z = new THREE.Vector3(0, 0, -1).applyQuaternion(inverse);
      sceneUniforms.uRayBasis.value.set(x.x, y.x, z.x, x.y, y.y, z.y, x.z, y.z, z.z);
    }
    sceneUniforms.uCamPos.value.copy(camera).sub(view.position).applyQuaternion(inverse).divideScalar(effectiveScale);

    // assembleUniforms / makeUniforms derived values.
    sceneUniforms.uEpsScale.value = (1 / Math.max(effectiveScale, 1)) * Math.max(1, 0.15 / Math.max(effectiveScale, 1e-4));
    sceneUniforms.uBubbleR.value = liveBubble / Math.max(effectiveScale, 0.001);
    sceneUniforms.uBubbleK.value = config.bubbleFadeWidth / Math.max(effectiveScale, 0.001);
    const kleinian = config.family === 'kleinian';
    const floor = kleinian ? 0.02 : 0.15, cap = kleinian ? 420 : 80, far = kleinian ? 24 : 12;
    let maxDist = Math.min(cap, far / Math.max(Math.min(effectiveScale, view.scale), floor));
    if (effectiveScale < floor) {
      const cameraDistance = camera.clone().sub(view.position).length();
      maxDist = Math.max(maxDist, Math.min(880, (cameraDistance + far) / Math.max(effectiveScale, 1e-4)));
    }
    sceneUniforms.uMaxDist.value = Math.max(4, Math.min(Math.max(cap, 880), maxDist));
    // Cone marching is sized from the full-resolution height, as in the app.
    sceneUniforms.uConeScale.value = (2 * tanHalfY / height) * config.coneStrength * 6;
  }

  function draw() {
    const width = Math.max(1, Math.round(canvas.clientWidth * pixelRatio));
    const height = Math.max(1, Math.round(canvas.clientHeight * pixelRatio));
    const targetWidth = Math.max(1, Math.round(width * renderScale));
    const targetHeight = Math.max(1, Math.round(height * renderScale));
    updateUniforms(width, height);
    sceneUniforms.uTargetSize.value.set(targetWidth, targetHeight);
    const size = { width, height, targetWidth, targetHeight };
    gfx.draw(size);
    return size;
  }

  // GPU time for one frame: draw several, then wait for the GPU to finish them.
  // `advance` steps the animation between frames.
  async function measure(frames = 20, advance = 0) {
    draw(); await gfx.finish();
    const start = performance.now();
    let size;
    for (let i = 0; i < frames; i++) { if (advance) liveBubble = applyLive(stepMusic(advance)); size = draw(); }
    await gfx.finish();
    return { ...size, renderScale, msPerFrame: (performance.now() - start) / frames };
  }
  Object.assign(window, { __measure: measure, __view: view, __uniforms: sceneUniforms, __levels: levels,
    __redraw: () => { dirty = true; }, __setScale: (v) => { renderScale = v; dirty = true; },
    __setPlaying: (v) => { playing = v; dirty = true; }, __xr: xr });

  // ── Frame loop ───────────────────────────────────────────────────────────
  let last = performance.now(), smoothedMs = 16, frames = 0, lastSize = null;
  const hud = $('hud');
  function advance(dt) {
    liveBubble = applyLive(stepMusic(dt));
    if (spinOn && !pointers.size && !xr.holding) spin(spinSpeed * dt);
    if (zoomCfg && zoomOn) stepZoom(dt);
  }
  function frame(now) {
    requestAnimationFrame(frame);
    const dt = Math.min(0.1, Math.max(0, (now - last) / 1000));
    if (playing) smoothedMs += ((now - last) - smoothedMs) * 0.1;
    last = now;
    if (!visible || xr.presenting) return;     // in a headset the XR session draws
    if (playing) advance(dt);
    else if (!dirty) return;                    // a still view costs nothing
    dirty = false;
    lastSize = draw();
    if (playing && $('auto').checked && ++frames % 30 === 0) {
      // Hold the frame rate by trading render scale, never above the authored one.
      if (smoothedMs > 21 && renderScale > 0.25) renderScale = Math.max(0.25, renderScale - 0.04);
      else if (smoothedMs < 17.5 && renderScale < authoredScale) renderScale = Math.min(authoredScale, renderScale + 0.02);
      syncScale();
    }
    if (!playing || frames % 10 === 0) {
      hud.textContent = `${config.name} · experimental web export (unsupported)\n${lastSize.targetWidth}×${lastSize.targetHeight} → ${lastSize.width}×${lastSize.height}\n` +
        (playing ? `${(1000 / smoothedMs).toFixed(0)} fps` : 'paused') + `\ndrag: turn · scroll/pinch: zoom · WASD QE: move`;
    }
  }
  if ('IntersectionObserver' in window) {
    new IntersectionObserver((entries) => {
      visible = entries[entries.length - 1].isIntersecting;
      last = performance.now(); dirty = true;
    }).observe(canvas);
  }

  // ── Controls ─────────────────────────────────────────────────────────────
  const eye = new THREE.Vector3(0, 0, 3);
  function turn(dx, dy) {
    const q = new THREE.Quaternion().setFromEuler(new THREE.Euler(dy, dx, 0, 'YXZ'));
    // Turn about the camera, not the model origin, so the view pivots in place.
    view.position.sub(eye).applyQuaternion(q).add(eye);
    view.rotation.premultiply(q).normalize();
    dirty = true;
  }
  function spin(angle) {
    // Turn the model about its own vertical axis, in place: it revolves in front of the camera.
    const axis = new THREE.Vector3(0, 1, 0).applyQuaternion(view.rotation);
    view.rotation.premultiply(new THREE.Quaternion().setFromAxisAngle(axis, angle)).normalize();
    dirty = true;
  }
  function zoom(factor) {
    // Scale about the camera so zooming moves through the scene in place.
    view.position.sub(eye).multiplyScalar(factor).add(eye);
    view.detailScale *= factor;
    dirty = true;
  }
  const pointers = new Map();
  let pinch = 0;
  canvas.addEventListener('pointerdown', (e) => { pointers.set(e.pointerId, { x: e.clientX, y: e.clientY }); canvas.setPointerCapture(e.pointerId); pinch = 0; });
  const release = (e) => { pointers.delete(e.pointerId); pinch = 0; };
  canvas.addEventListener('pointerup', release);
  canvas.addEventListener('pointercancel', release);
  canvas.addEventListener('pointermove', (e) => {
    const p = pointers.get(e.pointerId);
    if (!p) return;
    if (pointers.size === 1) turn((e.clientX - p.x) * 0.005, (e.clientY - p.y) * 0.005);
    p.x = e.clientX; p.y = e.clientY;
    if (pointers.size === 2) {
      const [a, b] = [...pointers.values()];
      const distance = Math.hypot(a.x - b.x, a.y - b.y);
      if (pinch > 0 && distance > 0) zoom(distance / pinch);
      pinch = distance;
    }
  });
  // Embedded in a page, the wheel scrolls the page rather than zooming.
  if (!embed) canvas.addEventListener('wheel', (e) => { e.preventDefault(); zoom(Math.exp(-e.deltaY * 0.001)); }, { passive: false });
  window.addEventListener('keydown', (e) => {
    if (e.target instanceof HTMLInputElement) return;
    const step = 0.15;
    const moves = { w: [0, 0, step], s: [0, 0, -step], a: [step, 0, 0], d: [-step, 0, 0], q: [0, step, 0], e: [0, -step, 0] };
    if (moves[e.key]) { view.position.add(new THREE.Vector3(...moves[e.key])); dirty = true; }
    if (e.key === ' ') { e.preventDefault(); $('play').click(); }
  });
  window.addEventListener('resize', () => { dirty = true; });

  // ── Panel ────────────────────────────────────────────────────────────────
  function syncScale() { $('scale').value = renderScale; $('scaleOut').textContent = renderScale.toFixed(2); }
  function syncSpin() {
    $('spinOn').checked = spinOn; $('spin').value = spinSpeed; $('spinOut').textContent = spinSpeed.toFixed(2);
  }
  $('spinOn').addEventListener('change', (e) => { spinOn = e.target.checked; });
  function syncZoom() {
    if (!zoomCfg) return;
    $('zoomRows').hidden = false;
    $('zoomOn').checked = zoomOn; $('zoomRate').value = zoomRate; $('zoomRateOut').textContent = zoomRate.toFixed(2);
  }
  $('zoomOn').addEventListener('change', (e) => { zoomOn = e.target.checked; });
  $('zoomRate').addEventListener('input', (e) => { zoomRate = Number(e.target.value); zoomOn = zoomRate !== 0; syncZoom(); });
  $('spin').addEventListener('input', (e) => { spinSpeed = Number(e.target.value); spinOn = spinSpeed !== 0; syncSpin(); });
  function syncPlay() { $('play').textContent = playing ? 'Pause' : 'Play'; }
  $('amount').value = music.amount; $('amountOut').textContent = Number(music.amount).toFixed(2);
  $('amount').addEventListener('input', (e) => { music.amount = Number(e.target.value); $('amountOut').textContent = music.amount.toFixed(2); });
  $('scale').addEventListener('input', (e) => { renderScale = Number(e.target.value); $('auto').checked = false; syncScale(); dirty = true; });
  $('play').addEventListener('click', () => {
    playing = !playing; last = performance.now(); syncPlay(); dirty = true;
    if (media) playing ? media.play().catch(() => {}) : media.pause();
  });
  $('fold').addEventListener('click', () => { const closed = $('panel').classList.toggle('closed'); $('fold').textContent = closed ? '+' : '–'; });
  function buildSliders() {
    $('sliders').textContent = '';
    config.params.forEach((p) => {
      const value = base.fp[p.index];
      const row = document.createElement('div'); row.className = 'slider';
      const label = document.createElement('label'); label.textContent = p.name; label.htmlFor = 'fp' + p.index;
      const input = document.createElement('input'); input.type = 'range'; input.id = 'fp' + p.index;
      // Scenes author values outside the catalog range; widen the slider to hold them.
      input.min = Math.min(p.min, value); input.max = Math.max(p.max, value); input.step = 0.001; input.value = value;
      const out = document.createElement('output'); out.textContent = value.toFixed(2);
      input.addEventListener('input', () => {
        base.fp[p.index] = Number(input.value); out.textContent = base.fp[p.index].toFixed(2);
        if (!playing) liveBubble = applyBase();
        dirty = true;
      });
      row.append(label, input, out); $('sliders').append(row);
    });
  }
  $('reset').addEventListener('click', () => {
    resetState(); mapState.forEach((s) => Object.assign(s, { phase: 0, decay: 0, drift: 0, lfo: 0, smooth: 0 }));
    renderScale = authoredScale; buildSliders(); syncScale();
    spinSpeed = authoredSpin || 0.15; spinOn = authoredSpin !== 0; syncSpin();
    if (zoomCfg) { zoomRate = zoomCfg.rate; zoomOn = true; sceneUniforms.uZoomPhase.value = zoomCfg.phase; syncZoom(); }
    liveBubble = applyBase(); dirty = true;
  });

  // Benchmark: full resolution, no frame-rate governor, GPU time per frame.
  $('bench').addEventListener('click', () => {
    const was = { playing, renderScale, auto: $('auto').checked };
    playing = false; $('auto').checked = false; renderScale = 1;
    $('benchOut').textContent = 'Measuring…';
    setTimeout(async () => {
      const still = await measure(20, 0), moving = await measure(20, 1 / 60);
      window.__bench = { still, moving };
      $('benchOut').textContent = `${still.targetWidth}×${still.targetHeight} at 100%\nstill ${still.msPerFrame.toFixed(1)} ms · animated ${moving.msPerFrame.toFixed(1)} ms per frame`;
      renderScale = was.renderScale; $('auto').checked = was.auto; playing = was.playing;
      last = performance.now(); syncScale(); syncPlay(); dirty = true;
    }, 60);
  });

  // Audio file: analysed in the browser, never uploaded.
  let media = null;
  $('file').addEventListener('change', async (e) => {
    const file = e.target.files[0];
    if (!file) return;
    try {
      const context = new (window.AudioContext || window.webkitAudioContext)();
      if (media) media.pause();
      media = new Audio(URL.createObjectURL(file)); media.loop = true;
      const node = context.createMediaElementSource(media);
      analyser = context.createAnalyser(); analyser.fftSize = 2048; analyser.smoothingTimeConstant = 0.5;
      spectrum = new Uint8Array(analyser.frequencyBinCount); sampleRate = context.sampleRate;
      node.connect(analyser); analyser.connect(context.destination);
      await context.resume(); await media.play();
      playing = true; syncPlay();
      $('source').textContent = 'Driving: ' + file.name;
    } catch (error) {
      analyser = null;
      $('source').textContent = 'Could not play that file; using the built-in beat.';
    }
  });

  // ── WebXR hooks (webxr.js) ─────────────────────────────────────────────
  // Units: how many model-view units one metre is in the headset (?units=, default 1:
  // the camera's 3 units to the model become 3 m in front of you).
  const xrUnits = Number(query.get('units')) || 1;
  Object.assign(xr, {
    advance(dt) { if (playing) advance(dt); },
    eye(xrView, width, height) {
      const p = xrView.transform.position, q = xrView.transform.orientation;
      updateUniforms(width, height, { position: p, orientation: q, projection: xrView.projectionMatrix });
      const size = { width, height, targetWidth: Math.max(1, Math.round(width * xr.renderScale)),
                     targetHeight: Math.max(1, Math.round(height * xr.renderScale)) };
      sceneUniforms.uTargetSize.value.set(size.targetWidth, size.targetHeight);
      return size;
    },
    // Turn the model about its own centre (a grab), yaw then pitch, in radians.
    rotate(yaw, pitch) {
      const q = new THREE.Quaternion().setFromEuler(new THREE.Euler(pitch, yaw, 0, 'YXZ'));
      view.rotation.premultiply(q).normalize();
    },
    zoom,
    reset() { $('reset').click(); },
    togglePlay() { $('play').click(); },
    enter() { xr.presenting = true; document.body.classList.add('xr'); },
    exit() { xr.presenting = false; document.body.classList.remove('xr'); last = performance.now(); dirty = true; },
  });

  try {
    buildSliders(); syncScale(); syncPlay(); syncSpin(); syncZoom();
    if (!music.mappings.length) $('source').textContent = 'This scene has no music mappings.';
    if (gfx.compile) await gfx.compile();
    requestAnimationFrame(frame);
    window.__ready = true;
  } catch (error) {
    fail(String(error && error.stack || error));
  }
}
