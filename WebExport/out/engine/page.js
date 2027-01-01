// The page around the engine: the Mac app's tabs and controls, and what a mouse, a finger or a key does to the picture.
import { Library } from '../vr/repo.js?v=';
import { Motion, Pace } from '../vr/motion.js?v=';
import { readScene, unpack } from '../vr/scene-file.js?v=';
import { Engine, SAMPLES } from './engine.js?v=';
import { TABS, cardsOf, read, write } from './controls.js?v=';

const $ = (id) => document.getElementById(id), canvas = $('picture'), HALF = Math.tan(Math.PI / 6);   // the app's camera: 60 degrees high, 3 in front
const make = (tag, more = {}, ...inside) => { const e = Object.assign(document.createElement(tag), more); e.append(...inside); return e; };
const motion = new Motion(), pace = new Pace();
let engine, library, headset = null, entry = null, original = null, body = null, scene = null, ready = null, tab = null, page = null;
let clock = 0, last = 0, isPaused = matchMedia('(prefers-reduced-motion: reduce)').matches, isDirty = false, isAsked = false, stirred = -1e9, changed = -1e9, sample = 0, wasDriven = false, resolution = 1, turnNumber = 0;
const say = (text) => { $('note').textContent = text; };

// ── The scene. A control changes its file, and it is read again from that ──
async function open(wanted) {
  const number = ++turnNumber; entry = wanted; say('Loading…'); history.replaceState(null, '', `#${wanted.id.split('/').map(encodeURIComponent).join('/')}`); document.title = `${wanted.name} · Threshold`;
  try {
    const answer = await fetch(wanted.url); if (!answer.ok) throw new Error(`GitHub has no ${wanted.name} (${answer.status}).`);
    const file = await unpack(await answer.arrayBuffer()); if (number !== turnNumber) return;
    original = file; body = structuredClone(file); clock = 0; say('Preparing its shader…'); if (await apply(true)) { motion.reset(scene.position); pace.rest(); stir(); say(scene.missing.length ? `Not shown here: ${scene.missing.join(', ')}.` : ''); lay(); }
  } catch (problem) { if (number === turnNumber) { console.error(problem); say(problem.message.split('\n')[0]); } }
}
/// Reads the file as it is now and gets its programs. While they are made, the picture goes on with the ones before.
let applying = 0;
async function apply(isNew = false) {
  const number = ++applying, opened = turnNumber, made = await readScene(body, (wanted) => library.effect(wanted)); made.helpers = await library.helpers(made.formula);
  const next = await engine.prepare(made); if (number !== applying || opened !== turnNumber) return false;
  const moves = !ready || next.shape !== ready.shape || `${made.parameters}` !== `${scene?.parameters}`; scene = made; ready = next; if (moves && !isNew) stir(); redraw(); return true;
}
let isWaiting = false;
function edit(change, isShown = false) {
  change(body); if (isWaiting) return; isWaiting = true;
  requestAnimationFrame(async () => { isWaiting = false; try { await apply(); if (isShown) lay(); } catch (problem) { console.error(problem); say(problem.message.split('\n')[0]); } });
}

// ── The picture ──
/// Something moves that makes every ray start again: the picture is then drawn as fine as there is time for, and in full once it rests.
function stir() { stirred = performance.now(); redraw(); }
function redraw() { isDirty = true; changed = performance.now(); ask(); }
function ask() { if (!isAsked && !headset?.session) { isAsked = true; requestAnimationFrame(draw); } }
function isMoving() { const v = scene.palette; return v.cycling !== 0 || (v.pulseAmount > 0 && v.pulseRate !== 0) || (v.hueAmount > 0 && v.hueSpeed !== 0) || [scene.surface, ...scene.atmospheres].some((e) => e && /\.\s*time\b/.test(e.file.source)); }
function draw(now) {
  isAsked = false; if (!ready || document.hidden || headset?.session) return; if (engine.waiting > 1) return ask();   // no picture is begun while two are on their way: they would only come later
  const isStirred = now - stirred < 250, isDriven = isStirred || fingers.size > 0, moves = isMoving() && !isPaused, by = Math.min(Math.max(now - last, 0), 100) / 1000;
  if (moves) clock += by; if (isStirred && now - last < 200) pace.frame(now); else pace.rest(); last = now;
  // Once nothing has changed for a moment, the same picture is drawn again with its rays moved a little, and averaged with the ones before.
  if (wasDriven && !isDriven) isDirty = true; wasDriven = isDriven;   // the average begins with a full picture, not with the last one that was made in haste
  const isFirst = isDirty || moves || isStirred, rests = !moves && !isDriven;   // a hand that pauses may go on: the full picture waits until it lets go
  if (isFirst) sample = 0; else if (rests && now - changed > 250) sample++;
  if (isFirst || (rests && sample)) {
    isDirty = false; const sharp = Math.min(devicePixelRatio || 1, 2), [w, h] = [canvas.clientWidth, canvas.clientHeight].map((x) => Math.max(Math.round(x * sharp), 16)); if (canvas.width !== w || canvas.height !== h) { canvas.width = w; canvas.height = h; }
    const scale = resolution * (isDriven ? pace.scale : 1), wide = HALF * w / h, size = [w, h].map((x) => Math.max(Math.round(x * scale), 16));
    // what is thinner than two pixels may be missing while the view moves, never once it rests
    engine.draw(ready, motion.view([0, 0, 3], [1, 0, 0], [0, 1, 0], [0, 0, -1], [-wide, -HALF, 2 * wide, 2 * HALF]), size, { time: clock, sample, isAdaptive: isDriven }); measured(size); drawn(size, moves || isDriven);
  }
  if (moves || isStirred || (rests && sample + 1 < SAMPLES)) ask();
}

/// How fast it draws, in a corner. While something moves: pictures a second, the time one takes the graphics device, and its size, which a drag
/// lowers. A picture at rest is not drawn again and has no rate: then the time and the size of a full one.
const speed = { times: [], size: null, isMoving: false, written: 0, timer: 0 };
function drawn(size, moves) { if (moves !== speed.isMoving) speed.times = []; speed.size = size; speed.isMoving = moves; engine.finished ??= finished; }
function finished(ms, now) { if (headset?.session) return; speed.times.push([now, ms]); clearTimeout(speed.timer); if (now - speed.written > 250) tell(now); else speed.timer = setTimeout(() => tell(now), 250); }
function tell(now) {
  const { times, size, isMoving } = speed; speed.written = performance.now(); while (times.length > 1 && now - times[0][0] > 1000) times.shift(); if (!times.length) return;
  const each = times.map(([, ms]) => ms).sort((a, b) => a - b)[times.length >> 1], past = now - times[0][0], rate = past > 200 ? `${Math.round((times.length - 1) * 1000 / past)} fps` : '';
  $('speed').textContent = [isMoving ? rate : 'At rest', `${each < 10 ? each.toFixed(1) : Math.round(each)} ms`, size.join('×')].filter(Boolean).join(' · ');
}

// ── The panel ──
function lay() {
  $('tabs').replaceChildren(...TABS.map((t) => { const b = make('button', { textContent: t.name, onclick: () => { [tab, page] = tab === t ? [null, null] : [t, t.pages[0].id]; lay(); } }); if (t === tab) b.setAttribute('aria-current', 'true'); return b; }));
  $('panel').hidden = !tab; engine.isTiming = page === 'metrics'; if (!tab) return;
  $('pages').replaceChildren(...(tab.pages.length > 1 ? tab.pages.map((p) => { const b = make('button', { textContent: p.name, onclick: () => { page = p.id; lay(); } }); if (p.id === page) b.setAttribute('aria-current', 'true'); return b; }) : []));
  $('cards').replaceChildren(...(page === 'scenes' ? scenes() : !scene ? [] : page === 'gradients' ? [gradient()] : page === 'metrics' ? [metrics()] : [...(page === 'tuning' ? [tuning()] : []), ...cardsOf(page, body, scene).map(cardOf)])); if (page === 'metrics') redraw();
}
function cardOf({ title, tint, controls, note, isOn }) {
  const card = make('section', { className: `card ${tint}` }); if (title) { const head = make('h2', {}, title); if (isOn) head.append(switchOf(isOn, true)); card.append(head); } if (note) card.append(make('p', { textContent: note }));
  if (!isOn || isOn.get(body)) card.append(...controls.map(rowOf)); return card;
}
const switchOf = (c, isShown) => { const box = make('input', { type: 'checkbox', checked: c.get(body), onchange: () => edit((b) => c.set(b, box.checked), isShown) }); box.setAttribute('aria-label', c.label); return box; };
const hex = (v) => `#${v.map((x) => Math.round(255 * Math.min(Math.max(x, 0), 1)).toString(16).padStart(2, '0')).join('')}`, parts = (text) => [1, 3, 5].map((k) => parseInt(text.slice(k, k + 2), 16) / 255);
let named = 0;
function rowOf(c) {
  if (c.kind === 'choice') return make('div', { className: 'choices' }, ...c.options.map(([name, what], k) => { const b = make('button', { onclick: () => edit((x) => c.set(x, k), true) }, name, make('small', { textContent: what })); b.setAttribute('aria-pressed', c.get(body) === k); return b; }));
  const id = `c${named++}`, row = make('div', { className: 'row' }, make('label', { htmlFor: id, textContent: c.label }));
  if (c.kind === 'switch') { const box = switchOf(c); box.id = id; row.append(box); return row; }
  if (c.kind === 'color') { const well = make('input', { type: 'color', id, value: hex(c.get(body)), oninput: () => edit((b) => c.set(b, parts(well.value))) }); row.append(well); return row; }
  return sliderOf(c, id, row, (x) => edit((b) => { if (c.pair) write(b, c.pair[0], read(b, ...c.pair)); c.set(b, x); }));
}
/// A slider with its number beside it. The number may go past the slider's ends, as in the app.
function sliderOf(c, id, row, put) {
  const value = c.get(body), step = c.isWhole ? 1 : (c.high - c.low) / 1000, text = (x) => c.isWhole ? String(Math.round(x)) : String(Number(x.toFixed(3)));
  const bar = make('input', { type: 'range', id, min: c.low, max: c.high, step }), number = make('input', { type: 'number', step: 'any', value: text(value) }); bar.value = value; number.setAttribute('aria-label', `${c.label}, number`);
  bar.oninput = () => { number.value = text(bar.valueAsNumber); put(bar.valueAsNumber); }; number.onchange = () => { const x = number.valueAsNumber; if (!Number.isFinite(x)) { number.value = text(c.get(body)); return; } bar.value = x; put(c.isWhole ? Math.round(x) : x); };
  row.append(bar, number); return row;
}
function scenes() {
  return [make('ul', { className: 'scenes' }, ...library.scenes.filter((s) => !s.isAnimation).map((s) => { const b = make('button', { textContent: s.name, onclick: () => { open(s); for (const o of document.querySelectorAll('.scenes [aria-current]')) o.removeAttribute('aria-current'); b.setAttribute('aria-current', 'true'); } }); if (s === entry) b.setAttribute('aria-current', 'true'); return make('li', {}, b); }))];
}
/// The gradient's stops. Colours are linear in the file, and a colour well shows them as the app's editor does, as they are.
function gradient() {
  const stops = scene.palette.stops.map((s) => [...s]), ramp = make('div', { className: 'ramp' }), paint = () => { ramp.style.background = `linear-gradient(90deg, ${[...stops].sort((a, b) => a[3] - b[3]).map((s) => `${hex(s.slice(0, 3))} ${100 * s[3]}%`).join(', ')})`; };
  const put = () => { paint(); edit((b) => write(b, 'gradientState.gradient.stops', stops.map((s) => ({ color: s.slice(0, 3), position: s[3] })))); }; paint();
  return make('section', { className: 'card purple' }, make('h2', { textContent: 'Gradient Coloring' }), ramp, make('div', { className: 'stops' }, ...stops.map((s, k) => {
    const row = make('div', { className: 'row' }), well = make('input', { type: 'color', value: hex(s.slice(0, 3)), oninput: () => { [s[0], s[1], s[2]] = parts(well.value); put(); } }); well.setAttribute('aria-label', `Color ${k + 1}`); row.append(well);
    return sliderOf({ label: `Position ${k + 1}`, low: 0, high: 1, get: () => s[3] }, `s${k}`, row, (x) => { s[3] = Math.min(Math.max(x, 0), 1); put(); });
  })));
}
function tuning() {
  const row = make('div', { className: 'row' }, make('label', { htmlFor: 'resolution', textContent: 'Resolution Scale' }));
  return make('section', { className: 'card blue' }, sliderOf({ label: 'Resolution Scale', low: 0.25, high: 1, get: () => resolution }, 'resolution', row, (x) => { resolution = Math.min(Math.max(x, 0.1), 2); redraw(); }));
}
const STAGES = { clear: 'Clear the way', march: 'March the rays', nearby: 'Surfaces they land on', look: 'Look', between: 'Choose the pixels', gather: 'Smooth', filter: 'Filters', show: 'Show' };
function metrics() {
  const rows = Object.entries(STAGES).map(([id, name]) => make('tr', {}, make('td', { textContent: name }), make('td', { id: `t-${id}`, textContent: '–' })));
  return make('section', { className: 'card teal' }, make('h2', { textContent: 'Graphics time' }), make('table', {}, make('tbody', {}, ...rows, make('tr', {}, make('td', { textContent: 'Picture' }), make('td', { id: 't-size' })))), make('p', { textContent: 'The last time each stage ran, in milliseconds. A stage with nothing new to do does not run.' }));
}
let shownTimes = null;
function measured(size) { if (page !== 'metrics') return; $('t-size').textContent = size.join('×'); const { times } = engine; if (!times || times === shownTimes) return; shownTimes = times; for (const [id, ms] of Object.entries(times)) { const at = $(`t-${id}`); if (at) at.textContent = ms.toFixed(2); } }

// ── Mouse, touch and keys ──
const fingers = new Map(), turn = (x, y) => { motion.rotate(x, [0, 1, 0]); motion.rotate(y, [1, 0, 0]); stir(); }, zoom = (by) => { motion.zoom(by); stir(); };
canvas.addEventListener('pointerdown', (e) => { canvas.setPointerCapture(e.pointerId); fingers.set(e.pointerId, [e.clientX, e.clientY]); });
for (const name of ['pointerup', 'pointercancel']) canvas.addEventListener(name, (e) => { fingers.delete(e.pointerId); redraw(); });
canvas.addEventListener('pointermove', (e) => {
  const from = fingers.get(e.pointerId); if (!from) return; const to = [e.clientX, e.clientY], other = [...fingers].find(([id]) => id !== e.pointerId)?.[1];
  if (other) { const [a, b] = [from, to].map((p) => Math.hypot(p[0] - other[0], p[1] - other[1])); if (a > 5 && b > 5) zoom(b / a); } else turn((to[0] - from[0]) * 0.006, (to[1] - from[1]) * 0.006);
  fingers.set(e.pointerId, to);
});
canvas.addEventListener('wheel', (e) => { e.preventDefault(); zoom(Math.exp(-e.deltaY * (e.deltaMode ? 0.03 : 0.0015))); }, { passive: false });
const pause = () => { isPaused = !isPaused; $('pause').textContent = isPaused ? 'Play' : 'Pause'; redraw(); }, KEYS = { ArrowLeft: () => turn(-0.08, 0), ArrowRight: () => turn(0.08, 0), ArrowUp: () => turn(0, -0.08), ArrowDown: () => turn(0, 0.08), '+': () => zoom(1.08), '=': () => zoom(1.08), '-': () => zoom(1 / 1.08), ' ': pause };
canvas.addEventListener('keydown', (e) => { const act = !e.ctrlKey && !e.metaKey && !e.altKey && KEYS[e.key]; if (act) { e.preventDefault(); act(); } });
$('pause').textContent = isPaused ? 'Play' : 'Pause'; $('pause').onclick = pause; $('again').onclick = () => { motion.reset(); stir(); }; $('undo').onclick = () => { if (original) { body = structuredClone(original); edit(() => {}, true); } };
new ResizeObserver(stir).observe(canvas); document.addEventListener('visibilitychange', redraw);
function follow() { let id = ''; try { id = decodeURIComponent(location.hash.slice(1)); } catch { /* not an address this page wrote */ } const all = library.scenes.filter((s) => !s.isAnimation), found = all.find((s) => s.id === id) ?? (entry ? null : all[0]); if (found && found !== entry) open(found); }

// ── The headset. Its button and its code are only there where the browser can show WebGPU in VR ──
const canWear = async () => typeof XRGPUBinding === 'function' && !!navigator.xr && await Promise.race([navigator.xr.isSessionSupported('immersive-vr').catch(() => false), new Promise((done) => setTimeout(() => done(false), 2000))]);
async function offerHeadset() {
  const { headsetFor } = await import('./headset.js?v='), button = $('enter');
  headset = headsetFor(engine, {
    motion, open, get scenes() { return library.scenes.filter((s) => !s.isAnimation); }, get entry() { return entry; }, get ready() { return ready; }, get clock() { return clock; }, get note() { return $('note').textContent; },
    tick(now) { const by = Math.min(Math.max(now - last, 0), 100) / 1000; last = now; if (ready && isMoving() && !isPaused) clock += by; },
  });
  button.onclick = async () => {
    button.disabled = true;   // pressed once: a headset allows one session
    try { await headset.enter((report) => { button.disabled = false; say(report); stir(); }); } catch (problem) { console.error(problem); button.disabled = false; say(`The headset did not start: ${problem.message}`); redraw(); }
  };
  button.hidden = false;
}

try {
  const isWorn = await canWear(); engine = await Engine.open(canvas, { isWorn }); engine.lost = () => { ready = null; say('The graphics device was lost. Reload the page to go on.'); };
  say('Reading the examples folder…'); library = await Library.open(new URLSearchParams(location.search).get('ref') || 'main'); lay(); addEventListener('hashchange', follow); follow(); if (isWorn) offerHeadset().catch((problem) => console.error(problem));
} catch (problem) { console.error(problem); say(problem.message); }
