// The page: the list of scenes, the picture, and what a mouse, a finger or a key does to it.
import { Library } from './repo.js?v=';
import { Motion, Pace, leading } from './motion.js?v=';
import { Playhead, blended, standing } from './animation-file.js?v=';
import { between } from './blend.js?v=';
import { shadersFor } from './shader.js?v=';
import { Headset, canEnter } from './xr.js?v=';
import { howMade, keep } from './made.js?v=';
import * as overrides from './overrides.js?v=';
import * as sway from './sway.js?v=';

const $ = (id) => document.getElementById(id), canvas = $('picture'), options = new URLSearchParams(location.search);
const api = document.body.dataset.api ?? 'webgl2';   // what the page draws with: webgpu/ says otherwise
const isEmbedded = options.has('embed'), spin = Number(options.get('spin')) || 0;   // only the picture, for a page that frames it; and turning by itself, in radians a second
/// Where the scene's middle sits in a framed picture, as the framing page's style sheet says in --shift on the frame: 0.4, 0 is well right of centre.
function shifted() {
  if (!isEmbedded) return [0, 0];
  try { const said = getComputedStyle(frameElement).getPropertyValue('--shift').split(','); return [0, 1].map((k) => Math.min(Math.max(Number(said[k]) || 0, -1), 1)); } catch { return [0, 0]; }
}
const EYE = [0, 0, 3], HALF = Math.tan(Math.PI / 6);   // the app's camera: 60 degrees high

const page = {
  motion: new Motion(), pace: new Pace(), scenes: [], entry: null, ready: null, note: '', clock: 0, isPaused: matchMedia('(prefers-reduced-motion: reduce)').matches, turnNumber: 0,
  /// Moves the colors on. A scene's own time stands still while it is not looked at.
  tick(now) {
    const by = this.isPaused ? 0 : Math.min(Math.max(now - last, 0), 100) / 1000; last = now;
    if (this.ready?.isMoving) this.clock += by; this.playing?.move(by); this.swayed = (this.swayed ?? 0) + by; if (isSwaying() && sway.move(this.ready.scene, this.swayed, by)) isDirty = true; if (isSpinning() && !headset?.session) this.motion.rotate(spin * by, [0, 1, 0]);
  },
  say(text) { this.note = text; $('note').textContent = text; },
  /// Loads a scene and shows it once its shader is ready. Until then the one before goes on.
  async open(entry, isAgain = false) {
    if (!entry || (entry === this.entry && !isAgain)) return; const number = ++this.turnNumber, isLatest = () => number === this.turnNumber; this.entry = entry; mark(); this.say('Loading…');
    try {
      const playing = entry.isAnimation ? new Playing(await this.library.animation(entry)) : null, scene = playing ? playing.animation.keyframes[0].scene : await this.library.scene(entry);
      if (spin && !playing) sway.take(scene);   // a page that asks for movement gets the scene's own, where it has some
      if (!isLatest()) return; this.say('Preparing its shader…'); await new Promise((next) => setTimeout(next, 30));   // so that the words show
      const ready = playing ? await playing.begin() : await this.renderer.prepare(scene); if (!isLatest()) return playing ? playing.forget() : this.renderer.forget(ready);
      if (this.playing) this.playing.forget(); else if (this.ready) this.renderer.forget(this.ready); this.playing = playing; this.motion.lead = null; this.ready = ready; playing?.move(0); this.clock = 0; this.motion.reset(scene.position); this.pace.rest(); isTouched = false; if (wanted.has(entry.id)) take(wanted.get(entry.id)); offerMade(); $('pause').hidden = !ready.isMoving && !spin; document.body.classList.add('drawn');
      const lost = playing ? playing.animation.missing : scene.missing; this.say(lost.length ? `Not shown here: ${lost.join(', ')}.` : ''); redraw(); if (overrides.isMeasured) measure(); else if (overrides.isTesting && !isEmbedded) timed(isLatest);
    } catch (problem) { if (!isLatest()) return; console.error(problem); if (this.playing) this.playing.forget(); else if (this.ready) this.renderer.forget(this.ready); this.playing = null; this.motion.lead = null; this.ready = null; offerMade(); redraw(); this.say(problem.message.split('\n')[0]); }
  },
};

// ── An animation ──
/// Plays an animation: scenes in a row, and a shader for each way from one to the next, which is made a little before it is needed.
class Playing {
  constructor(animation) { this.animation = animation; this.head = new Playhead(animation); this.ways = new Map(); this.cycled = 0; this.hued = 0; }
  /// The shader between two keyframes. Where their shaders differ in more than numbers it is the first one's, and the second comes at once at the end.
  way(from, to) {
    const key = `${from}>${to}`; let way = this.ways.get(key); if (way) return way;
    const frames = this.animation.keyframes, a = frames[from].scene, b = frames[to].scene, own = shadersFor(a), other = from === to ? own : shadersFor(b);
    const blocks = between(own.blocks, other.blocks), picture = between(own.picture, other.picture), filter = between(own.filter, other.filter), sampled = between(own.sampled, other.sampled), isBlended = picture !== null && (blocks !== null || !own.blocks) && (filter !== null || !own.filter);
    way = { isBlended, ready: null }; this.ways.set(key, way);
    way.made = page.renderer.prepare(a, isBlended ? { blocks, picture, sampled, filter, isMoving: true } : { ...own, isMoving: true }).then((ready) => { if (this.isGone) page.renderer.forget(ready); else way.ready = ready; }, (problem) => { console.error(problem); way.failed = problem; });
    return way;
  }
  /// A testing page's `?at=` holds the animation at one moment.
  pin() { const frames = this.animation.keyframes, head = this.head; if (overrides.at === null) return false; head.from = Math.min(Math.trunc(overrides.at), frames.length - 1); const next = head.next(head.from, head.isForward); head.elapsed = next ? (overrides.at % 1) * head.seconds(head.from, next.to) : 0; return true; }
  async begin() { this.pin(); const { from, to } = this.head.place, way = this.way(from, to); await way.made; if (way.failed) throw way.failed; return way.ready; }
  forget() { this.isGone = true; for (const way of this.ways.values()) if (way.ready) page.renderer.forget(way.ready); this.ways.clear(); }
  /// Moves on by some seconds and sets what is drawn: the shader of the way it is on, the numbers between its two scenes, and the view.
  move(by) {
    const frames = this.animation.keyframes, head = this.head;
    if (!this.pin()) head.advance(by, (from, to) => !!this.way(from, to).ready);
    const { from, to, along } = this.head.place, way = this.way(from, to), next = this.head.next(to, this.head.isForward); if (next) this.way(to, next.to);   // the way after this one, made meanwhile
    if (!way.ready) return; const t = way.isBlended ? along : 0, scene = blended(frames[from].scene, frames[to].scene, t), v = scene.palette;
    // The colors' turning is added up, because its speed changes along the way.
    this.cycled += v.cycling * by; this.hued += v.hueSpeed * by; scene.palette = { ...v, cycled: this.cycled, hued: this.hued };
    // The shader moves the scene in a straight line between its two places. The app turns it round, so the view makes up the difference.
    page.motion.lead = leading(scene.rows, standing(frames[from].pose, frames[to].pose, along)); page.motion.middle = blended(frames[from].pose.position, frames[to].pose.position, along);
    page.ready = { ...way.ready, scene, morph: t, isMoving: true };
  }
}

// ── How it was made ──
/// The link to the step by step page, with the numbers of now. A page that frames this one is told its address.
const made = () => howMade(page.ready?.scene, { name: page.entry?.name }), refreshMade = $('made') ? keep($('made'), made) : () => {};
// ── A saved view, for a page that frames this one ──
// The framing page sends the view a scene should open on, and asks for the view it has now. A view is how the scene is turned, sized and moved: eight numbers.
const wanted = new Map();
function take(view) { if (!Array.isArray(view) || view.length !== 8 || !view.every(Number.isFinite) || !(view[4] > 0)) return; page.motion.turn = view.slice(0, 4); page.motion.rotate(0, [0, 1, 0]); page.motion.scale = Math.min(Math.max(view[4], 0.02), 200); page.motion.shift = view.slice(5); isTouched = true; redraw(); }
if (isEmbedded && parent !== window) addEventListener('message', (e) => {
  if (e.origin !== location.origin || e.source !== parent) return;
  if (e.data?.kind === 'threshold-view') { wanted.set(e.data.id, e.data.view); if (page.entry?.id === e.data.id && page.ready) take(e.data.view); }
  if (e.data?.kind === 'threshold-view-asked' && page.entry) parent.postMessage({ kind: 'threshold-view-now', id: page.entry.id, view: [...page.motion.turn, page.motion.scale, ...page.motion.shift] }, location.origin);
});
function offerMade() { refreshMade(); if (isEmbedded && parent !== window) parent.postMessage({ kind: 'threshold-made', id: page.entry.id, href: made() }, location.origin); }

// ── The list ──
function list() {
  const box = $('scenes'), folders = Map.groupBy ? Map.groupBy(page.scenes, (s) => s.folder) : page.scenes.reduce((m, s) => m.set(s.folder, [...(m.get(s.folder) ?? []), s]), new Map());
  box.replaceChildren(...[...folders].sort(([a], [b]) => (b === 'Scenes') - (a === 'Scenes') || a.localeCompare(b)).map(([folder, scenes]) => {
    const part = document.createElement('section'), title = document.createElement('h2'), rows = document.createElement('ul'); title.textContent = folder || 'Examples';
    rows.append(...scenes.map((s) => { const row = document.createElement('li'), link = document.createElement('a'); link.href = address(s); link.textContent = s.name; s.link = link; row.append(link); return row; })); part.append(title, rows); return part;
  }));
  page.scenes = [...box.querySelectorAll('a')].map((a) => page.scenes.find((s) => s.link === a));   // in the order they are shown
}
const address = (s) => `#${s.id.split('/').map(encodeURIComponent).join('/')}${overrides.tail()}`;
function mark() { for (const s of page.scenes) if (s === page.entry) { s.link.setAttribute('aria-current', 'true'); s.link.scrollIntoView({ block: 'nearest' }); } else s.link.removeAttribute('aria-current'); $('title').textContent = page.entry.name; document.title = `${page.entry.name} · Threshold`; if (location.hash !== address(page.entry)) history.replaceState(null, '', address(page.entry)); }
function follow() { let id; try { id = decodeURIComponent(overrides.named(location.hash).slice(1)); } catch { id = ''; } const found = page.scenes.find((s) => s.id === id); if (id && !found) page.say('That scene is not in the examples folder.'); const isAgain = overrides.retake(); if (isAgain) for (const s of page.scenes) s.link.href = address(s); page.open(found ?? (page.entry ? null : page.scenes[0]), isAgain); }

// ── The picture. It is drawn again only when something in it changed ──
let isAsked = false, isDirty = false, last = 0, settled = 0, isSeen = true, isTouched = false;
const isSwaying = () => !!spin && !page.playing && !!page.ready?.scene.sway?.isTaken && !page.isPaused;   // the scene moves as its own file says
const isPulsing = () => !page.playing && page.ready?.scene.palette.pulseAmount > 0;   // the app's Pulse: the scene's colours swell and let go
const isSpinning = () => !!spin && !isTouched && !!page.ready && !isSwaying() && !isPulsing();   // a scene with movement of its own is not turned as well
function redraw() { isDirty = true; clearTimeout(settled); ask(); }
function ask() { if (!isAsked && !headset?.session) { isAsked = true; requestAnimationFrame(draw); } }
function draw(now) {
  isAsked = false; if (headset?.session || document.hidden || !isSeen || overrides.isMeasured) return; const { ready, pace } = page, isMoving = (!!ready?.isMoving || isSpinning() || isSwaying()) && !page.isPaused;
  const held = overrides.held(); if (held) pace.scale = held; else if (now - last < 200) pace.frame(now); else pace.rest(); page.tick(now);
  if (isDirty || isMoving) { isDirty = false; paint(pace.scale); if (!held) settled = setTimeout(() => { if (!isMoving) paint(Math.min(1, 2 * pace.scale)); }, 250); ask(); }
}
function paint(scale) {
  if (headset?.session || !page.renderer) return;
  const { renderer, ready } = page, sharp = overrides.isMeasured ? devicePixelRatio || 1 : Math.min(devicePixelRatio || 1, 2), width = Math.max(Math.round(canvas.clientWidth * sharp), 1), height = Math.max(Math.round(canvas.clientHeight * sharp), 1);
  if (canvas.width !== width || canvas.height !== height) { canvas.width = width; canvas.height = height; }
  if (!ready) return renderer.blank();
  const h = HALF, w = h * width / height, shift = shifted(); renderer.draw(ready, { ...page.motion.view(EYE, [1, 0, 0], [0, 1, 0], [0, 0, -1], [-w * (1 + shift[0]), -h * (1 + shift[1]), 2 * w, 2 * h]), lean: [-w * shift[0], -h * shift[1]] }, [width, height].map((x) => Math.max(Math.round(x * scale), 16)), renderer.onto(width, height), { time: page.clock, ...(overrides.steps ? { steps: overrides.steps } : {}) });
}

/// On a testing page: how long one picture takes at full detail, whatever the screen's own pace. It is said under the picture.
async function timed(isLatest) {
  await new Promise((next) => setTimeout(next, 400)); const { renderer } = page, count = 8, said = page.note; if (!isLatest() || !page.ready || headset?.session) return;
  paint(1); await renderer.settle(); const from = performance.now(); for (let k = 0; k < count; k++) { paint(1); await renderer.settle(); }
  const each = (performance.now() - from) / count; if (isLatest() && page.note === said) page.say(`${each < 10 ? each.toFixed(1) : Math.round(each)} ms a picture at ${canvas.width}×${canvas.height}, ${renderer.name}${overrides.isChanged ? ', with the changes in the address' : ''}. ${said}`.trim());
}

/// A performance test: every frame is drawn at the screen's own resolution and full detail, and waited for.
/// Twice a second the page says how many pictures a second came, how long each took to draw, and tells a page that frames it.
let isMeasuring = false;
async function measure() {
  if (isMeasuring) return; isMeasuring = true;
  const shown = Object.assign(document.createElement('p'), { id: 'speed' }); shown.setAttribute('role', 'status'); canvas.after(shown);
  Object.assign(shown.style, { position: 'absolute', left: '1rem', top: '1rem', right: 'auto', maxWidth: 'calc(100% - 2rem)', margin: 0, padding: '.4rem .7rem', borderRadius: '8px', background: 'rgba(0, 0, 0, .7)', font: '600 1.05rem/1.4 ui-monospace, SFMono-Regular, Menlo, monospace', pointerEvents: 'none', whiteSpace: 'pre-wrap' });
  let since = performance.now(), before = since, frames = 0, work = 0, worst = 0;
  for (;;) {
    // A page nobody sees gets a frame a second at most: it goes on by the clock then, and the time to draw stays true.
    const now = await new Promise((next) => { let isGone = false; const go = (at) => { if (!isGone) { isGone = true; next(at); } }; requestAnimationFrame(go); setTimeout(() => go(performance.now()), 50); }); if (headset?.session || document.hidden || !page.ready) { since = before = performance.now(); frames = work = worst = 0; continue; }
    page.tick(now); const from = performance.now(); paint(1); await page.renderer.settle(); const done = performance.now();
    frames++; work += done - from; worst = Math.max(worst, done - before); before = done;
    if (done - since < 500) continue;
    const speed = { kind: 'threshold-speed', scene: page.entry?.name, stack: page.renderer.name, width: canvas.width, height: canvas.height, perSecond: 1000 * frames / (done - since), draw: work / frames, worst, canWear: !$('enter').disabled };
    shown.textContent = `${speed.perSecond.toFixed(1)} pictures a second\n${speed.draw.toFixed(1)} ms to draw one, ${worst.toFixed(0)} ms the slowest\n${speed.width}×${speed.height}, ${speed.stack}`;
    if (parent !== window) parent.postMessage(speed, location.origin); since = done; frames = work = worst = 0;
  }
}

// ── Mouse, touch and keys ──
const fingers = new Map();
function turn(x, y) { page.motion.rotate(x, [0, 1, 0]); page.motion.rotate(y, [1, 0, 0]); redraw(); }
canvas.addEventListener('pointerdown', (e) => { isTouched = true; canvas.setPointerCapture(e.pointerId); fingers.set(e.pointerId, [e.clientX, e.clientY]); });
for (const name of ['pointerup', 'pointercancel']) canvas.addEventListener(name, (e) => fingers.delete(e.pointerId));
canvas.addEventListener('pointermove', (e) => {
  const from = fingers.get(e.pointerId); if (!from) return; const others = [...fingers].filter(([id]) => id !== e.pointerId).map(([, p]) => p), to = [e.clientX, e.clientY];
  if (others.length) { const [o] = others, before = Math.hypot(from[0] - o[0], from[1] - o[1]), after = Math.hypot(to[0] - o[0], to[1] - o[1]); if (before > 5 && after > 5) page.motion.zoom(after / before); redraw(); } else turn((to[0] - from[0]) * 0.006, (to[1] - from[1]) * 0.006);
  fingers.set(e.pointerId, to);
});
if (!isEmbedded) canvas.addEventListener('wheel', (e) => { e.preventDefault(); page.motion.zoom(Math.exp(-e.deltaY * (e.deltaMode ? 0.03 : 0.0015))); redraw(); }, { passive: false });
const KEYS = { ArrowLeft: () => turn(-0.08, 0), ArrowRight: () => turn(0.08, 0), ArrowUp: () => turn(0, -0.08), ArrowDown: () => turn(0, 0.08), '+': () => page.motion.zoom(1.08), '=': () => page.motion.zoom(1.08), '-': () => page.motion.zoom(1 / 1.08), 0: () => page.motion.reset(), ' ': () => pause() };
canvas.addEventListener('keydown', (e) => { const act = !e.ctrlKey && !e.metaKey && !e.altKey && KEYS[e.key]; if (act) { e.preventDefault(); act(); redraw(); } });
function pause() { page.isPaused = !page.isPaused; showPause(); redraw(); }
function showPause() { $('pause').textContent = page.isPaused ? 'Play' : 'Pause'; }
$('pause').addEventListener('click', pause); $('reset').addEventListener('click', () => { page.motion.reset(); redraw(); });
$('menu').addEventListener('click', () => { const isOpen = document.body.classList.toggle('closed'); $('menu').setAttribute('aria-expanded', String(!isOpen)); });
new IntersectionObserver(([e]) => { isSeen = e.isIntersecting; if (isSeen && page.renderer) redraw(); }).observe(canvas);   // scrolled away in the page that frames it, it rests
new ResizeObserver(() => page.renderer && redraw()).observe(canvas); addEventListener('hashchange', follow);
// The testing page's variants: each link keeps the scene, and the one in use is marked.
const variants = () => { for (const a of document.querySelectorAll('#variants a[href^="?"], #variants a[href="./"]')) { const u = new URL(a.getAttribute('href').split('#')[0], location.href); u.hash = location.hash; a.href = u.href; a.toggleAttribute('aria-current', u.search === location.search); } };
variants(); addEventListener('hashchange', variants); document.addEventListener('visibilitychange', () => redraw());

// A page that fills the window has a button for the whole screen too. There its bar goes away while the pointer rests.
function fillScreen() {
  const button = $('whole'); if (!button) return; button.hidden = !document.fullscreenEnabled; let resting = 0;
  const wake = () => { document.body.classList.remove('resting'); clearTimeout(resting); if (document.fullscreenElement) resting = setTimeout(() => document.body.classList.add('resting'), 2500); };
  button.addEventListener('click', () => { if (document.fullscreenElement) document.exitFullscreen(); else { document.documentElement.requestFullscreen(); canvas.focus(); } });
  document.addEventListener('fullscreenchange', () => { button.textContent = document.fullscreenElement ? 'Leave full screen' : 'Full screen'; wake(); }); for (const name of ['pointermove', 'pointerdown', 'keydown', 'focusin']) addEventListener(name, wake);
}

// ── The headset ──
let headset = null;
async function offerHeadset() {
  const button = $('enter'), refresh = async () => { button.disabled = !await canEnter(page.renderer); button.title = !button.disabled ? '' : navigator.xr && !page.renderer.canWear ? `This browser does not draw VR with ${page.renderer.name} yet` : 'Open this page in the browser of a headset'; };
  await refresh(); navigator.xr?.addEventListener?.('devicechange', refresh);
  button.addEventListener('click', async () => {
    button.disabled = true;
    try { headset ??= new Headset(page); await headset.enter((report) => { button.disabled = false; if (report) page.say(report); page.pace.rest(); redraw(); if (overrides.isMeasured && parent !== window) parent.postMessage({ kind: 'threshold-vr', stack: page.renderer.name, scene: page.entry?.name, said: report, ...headset.result }, location.origin); }); } catch (problem) { console.error(problem); page.say(`The headset did not start: ${problem.message}`); button.disabled = false; redraw(); if (overrides.isMeasured && parent !== window) parent.postMessage({ kind: 'threshold-vr', stack: page.renderer.name, failed: problem.message }, location.origin); }
  });
  // A performance test that frames this page presses the button for the person who pressed its own.
  if (overrides.isMeasured && parent !== window) addEventListener('message', (e) => { if (e.origin === location.origin && e.source === parent && e.data?.kind === 'threshold-enter-vr' && !button.disabled) button.click(); });
}

try {
  document.body.classList.toggle('embed', isEmbedded); showPause(); fillScreen(); const { Renderer } = await (api === 'webgpu' ? import('./webgpu/renderer.js?v=') : api === 'fragments' ? import('./fragments/renderer.js?v=') : import('./renderer.js?v='));
  page.renderer = await Renderer.open(canvas); page.renderer.lost = () => { page.ready = null; page.say('The graphics device was lost. Reload the page to go on.'); }; offerHeadset(); page.say('Reading the examples folder…'); page.library = await Library.open(options.get('ref') || 'main'); page.scenes = page.library.scenes; list(); $('count').textContent = `${page.scenes.length} scenes${page.library.isOld ? ', as of the last visit' : ''}`; follow();
} catch (problem) { console.error(problem); page.say(problem.message); }
