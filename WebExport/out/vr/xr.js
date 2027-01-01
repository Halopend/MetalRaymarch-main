// A scene around the wearer of a headset. Each eye is drawn from its own place and with its own projection.
//
// Pinch or hold the trigger and move to turn the scene, use both hands to resize it, and pinch once away
// from the menu to hide or show it. The app does the same. The menu's Detail row trades sharpness for speed.
// Where the headset follows the fingers, a middle finger pinched to its thumb and moved changes the formula:
// the left hand its "Min" X, Y and Z and the right hand its "Max", which is what the app gives a Kleinian.
import { Pace } from './motion.js?v=';
import { Panel } from './xr-panel.js?v=';
import * as overrides from './overrides.js?v=';
import { add, cross, dot, scaled } from './scene-file.js?v=';

const three = (p) => [p.x, p.y, p.z], column = (m, k) => [m[k], m[k + 1], m[k + 2]];
const VERSION = new URL(import.meta.url).searchParams.get('v') ?? 'local';   // the commit, which the site's workflow puts behind every address
// Ways of drawing to compare on a headset, chosen in the address of a testing page, webgl2/ or webgpu/ (testing.html lists them). The published page takes none of them:
// ?foveate=1 draws the middle of each eye's view sharply and the rest at half the detail, ?flat=1 draws one eye and shows it to both,
// ?steps=200 follows each ray for fewer steps, ?smooth=0 asks for a picture without smoothed edges (WebGL 2), ?depth=0 for one without depth (WebGPU), ?detail=0.5 fixes the detail.
const number = (name) => overrides.asked.has(name) && Number.isFinite(Number(overrides.asked.get(name))) ? Number(overrides.asked.get(name)) : null;
const tried = () => ({ foveate: number('foveate') > 0, flat: number('flat') > 0, steps: number('steps'), isRough: number('smooth') === 0, isShallow: number('depth') === 0, detail: number('detail') ?? (overrides.asked.get('perf') === '1' ? 1 : null) });
let TRY = tried();   // a performance test draws every pixel
const AWAY = 2, MIDDLE = 0.5, HOME = [0, 0, 3];   // the wearer begins where the app's camera is, one unit a metre

export const canEnter = async (renderer) => !!navigator.xr && renderer.canWear && await navigator.xr.isSessionSupported('immersive-vr').catch(() => false);

export class Headset {
  /// - Parameter page: { renderer, motion, scenes, open(entry), tick(now) }, and `ready`, `entry` and `clock`: the scene being drawn and its time.
  constructor(page) {
    this.page = page; this.hands = new Map(); this.pinches = {};
    this.panel = new Panel(page.renderer.sheet(), (what, scene) => { if (what === 'open') page.open(scene); else if (what === 'reset') { page.motion.reset(); for (const h of page.ready?.scene.held ?? []) h.aim = h.initial; } else if (what === 'hide') this.panel.isShown = false; else if (what === 'finer') this.sharpen(0.1); else if (what === 'coarser') this.sharpen(-0.1); else if (what === 'auto') this.detail = null; else this.session?.end(); });
  }
  async enter(ended) {
    TRY = tried(); if (TRY.detail) this.detail = Math.min(Math.max(TRY.detail, 0.1), 1);
    // Asked for first: a headset only allows it right after a press.
    const session = await navigator.xr.requestSession('immersive-vr', this.page.renderer.session); this.session = session;
    session.addEventListener('end', () => { this.session = null; this.hands.clear(); this.page.motion.reset(); ended(this.report()); });
    try {
      this.worn = await this.page.renderer.wear(session, TRY); this.space = await session.requestReferenceSpace('local').catch(() => session.requestReferenceSpace('viewer'));
    } catch (problem) { await session.end(); throw problem; }
    this.seen = { frames: 0, poses: 0, eyes: 0, hands: 0, pinches: 0, problems: new Set() }; this.pinches = {}; this.before = 0; this.took = 0; this.shownTime = ''; const period = 1000 / (session.frameRate || 90); this.asks = session.frameRate; this.pace = this.page.renderer.pace?.(period) ?? new Pace(0.3, 0.2, period); if (this.detail) this.pace.scale = this.detail; this.drew = null; this.home = null; this.page.motion.reset(); this.panel.show({ isShown: true, scenes: this.page.scenes, current: this.page.entry }); this.panel.turnToCurrent();
    session.addEventListener('selectstart', (e) => this.begin(e)); session.addEventListener('selectend', (e) => this.finish(e)); session.addEventListener('inputsourceschange', (e) => { for (const s of e.removed) this.hands.delete(s); });
    session.requestAnimationFrame((now, frame) => this.draw(now, frame));
  }
  /// Sets by hand what part of the headset's pixels is drawn each way. Until then, and after Auto, the frame rate decides.
  sharpen(by) { this.detail = Math.min(Math.max(Math.round((this.pace.scale + by) * 10) / 10, 0.2), 1); this.pace.scale = this.detail; }
  /// What happened while the page could not be seen. A headset gives no other way to tell.
  report() {
    const { frames, poses, eyes, hands, pinches, problems } = this.seen ?? {}; if (!this.seen) return 'VR: it ended before it began.';
    return `VR ${VERSION}, ${this.page.renderer.name}: ${frames} frames, ${poses} with a head position, ${eyes} eyes drawn at ${Math.round(100 * this.pace.scale)}%, ${this.took.toFixed(1)} ms a frame where the headset asks for ${this.asks ? (1000 / this.asks).toFixed(1) : 'nothing'}, of ${this.worn.width}×${this.worn.height}. Fingers read ${hands} times, ${pinches} of them moving the formula. ${[...problems].join(' ') || 'No errors.'}`;
  }
  /// The same in numbers, for a page that lists sessions: `interval` is the mean time from one frame to the next, in ms.
  get result() {
    const { poses = 0, from = 0, to = 0, problems } = this.seen ?? {};
    return { frames: poses, seconds: (to - from) / 1000, interval: poses > 1 ? (to - from) / (poses - 1) : 0, detail: this.pace?.scale ?? 0, width: this.worn?.width ?? 0, height: this.worn?.height ?? 0, problems: [...(problems ?? [])].join(' ') };
  }
  /// Does one part of a frame. If it fails the others still show, and the page says so afterwards.
  attempt(part) { try { part(); return true; } catch (problem) { console.error(problem); if (this.seen.problems.size < 5) this.seen.problems.add(`${problem.message}.`); return false; } }
  /// Where an input is and points, or null while the headset does not know.
  read(source, frame) {
    const ray = frame.getPose(source.targetRaySpace, this.space); if (!ray) return null; const grip = source.gripSpace && frame.getPose(source.gripSpace, this.space), m = ray.transform.matrix;
    return { origin: three(ray.transform.position), way: scaled(column(m, 8), -1), hand: grip ? three(grip.transform.position) : null };
  }
  begin({ inputSource, frame }) {
    const at = this.read(inputSource, frame), on = at && this.panel.meets(at.origin, at.way); if (on) return this.panel.press(on);
    if (this.pinches[inputSource.handedness]?.isOn) return;   // that hand is busy with the formula
    this.hands.set(inputSource, { last: at, since: performance.now(), way: 0 });
  }
  finish({ inputSource }) {
    const hand = this.hands.get(inputSource); if (!hand) return; const isAlone = this.hands.size === 1; this.hands.delete(inputSource);
    if (isAlone && !hand.isPair && hand.way < 0.04 && performance.now() - hand.since < 350) { this.panel.show({ isShown: !this.panel.isShown }); if (this.panel.isShown && this.head) this.panel.place(this.head.at, this.head.forward); }
  }
  move(frame) {
    const { motion } = this.page, all = [...this.hands].map(([source, hand]) => ({ hand, now: this.read(source, frame) })).filter((h) => h.now), { right, up } = this.head;
    const [a, b] = all, spread = (p, q) => p?.hand && q?.hand ? Math.hypot(...add(p.hand, scaled(q.hand, -1))) : null;
    if (b) {
      // Resized around the place between the two pinches, which stays in the hands.
      a.hand.isPair = b.hand.isPair = true; const before = spread(a.hand.last, b.hand.last), after = spread(a.now, b.now), between = (p, q) => this.world(scaled(add(p.hand, q.hand), 0.5));
      if (before > 0.01 && after > 0.01) motion.zoomAbout(Math.min(Math.max(after / before, 0.8), 1.25), between(a.hand.last, b.hand.last), between(a.now, b.now));
    } else if (a?.hand.last) {
      // By how far the hand moved, or by where it points where only that is known.
      const { last } = a.hand, byHand = last.hand && a.now.hand, change = byHand ? add(a.now.hand, scaled(last.hand, -1)) : add(a.now.way, scaled(last.way, -1)), by = byHand ? 3 : 2, x = dot(change, right), y = dot(change, up);
      motion.rotate(by * x, up); motion.rotate(-by * y, right); a.hand.way += Math.hypot(x, y);
    }
    for (const h of all) h.hand.last = h.now;
    for (const { gamepad } of this.session.inputSources) if (gamepad?.axes.length >= 4) {   // a thumbstick turns and resizes too
      const [, , x, y] = gamepad.axes; if (Math.abs(x) > 0.15) motion.rotate(0.02 * x, up); if (Math.abs(y) > 0.15) motion.zoom(Math.exp(-0.015 * y));
    }
  }
  /// From the room to where the scene is: the wearer begins where the app's camera is.
  world(p) { return add(add(p, scaled(this.home, -1)), HOME); }
  /// Each hand's middle finger, pinched to the thumb and moved, changes three of the formula's numbers. (The app's SingleHandDragGestureEngine)
  fingers(frame) {
    const held = this.page.ready?.scene.held ?? [], within = (x, low, high) => Math.min(Math.max(x, low), high);
    for (const { hand, handedness } of this.session.inputSources) {
      if (!hand || !frame.getJointPose) continue; const state = this.pinches[handedness] ??= { isOn: false, at: null };
      const tip = (name) => { const joint = hand.get(name), pose = joint && frame.getJointPose(joint, this.space); return pose ? three(pose.transform.position) : null; };
      const thumb = tip('thumb-tip'), index = tip('index-finger-tip'), middle = tip('middle-finger-tip'); if (!thumb || !middle) { state.isOn = false; continue; } this.seen.hands++;
      const strength = (finger) => finger ? within(1 - (Math.hypot(...add(thumb, scaled(finger, -1))) - 0.02) / 0.03, 0, 1) : 0, pinch = strength(middle);
      const isOn = state.isOn ? pinch >= 0.3 : pinch >= 0.7 && pinch - strength(index) >= 0.15, at = scaled(add(thumb, middle), 0.5), group = held.find((h) => h.hand === handedness);
      if (isOn && state.isOn && group) {
        const change = add(at, scaled(state.at, -1)), far = Math.hypot(...change), by = far && Math.min(far * 5, 0.15) / far * (group.high - group.low);
        group.aim = group.aim.map((v, k) => within(v + change[k] * by, group.low, group.high)); this.seen.pinches++;
      }
      state.isOn = isOn; state.at = at;
    }
    for (const h of held) if (h.aim !== h.values) h.values = h.values.map((v, k) => Math.abs(h.aim[k] - v) < 1e-5 ? h.aim[k] : v + (h.aim[k] - v) * 0.3);   // eased, as the app eases a gesture
  }
  draw(now, frame) {
    const { session, page, panel, worn } = this; if (!session) return; session.requestAnimationFrame((n, f) => this.draw(n, f));
    const pose = frame.getViewerPose(this.space), { seen } = this; seen.frames++; if (!pose) return; seen.poses++;
    const m = pose.transform.matrix, at = three(pose.transform.position), forward = scaled(column(m, 8), -1); this.home ??= at; this.head = { at, forward, right: column(m, 0), up: column(m, 4) };
    if (!panel.middle || this.isNew !== session) { panel.place(at, forward); this.isNew = session; }
    seen.from ||= now; seen.to = now; if (this.before && now - this.before < 500) this.took += (now - this.before - this.took) * (this.took ? 0.05 : 1); this.before = now; if (seen.frames % 45 === 0) this.shownTime = this.took ? `${this.took.toFixed(0)} ms` : '';
    this.attempt(() => this.move(frame)); this.attempt(() => this.fingers(frame)); if (this.drew !== page.entry) { this.drew = page.entry; this.pace.rest(); } if (this.detail == null) this.pace.frame(now); page.tick(now);
    this.attempt(() => {
      let pointer = null; for (const s of session.inputSources) { const i = s.targetRayMode === 'gaze' ? null : this.read(s, frame); pointer ??= i && panel.meets(i.origin, i.way); }
      const detail = `${Math.round(100 * this.pace.scale)}%  ${this.shownTime}`, isAuto = this.detail == null;
      if (panel.current !== page.entry || panel.note !== page.note || panel.detail !== detail || panel.isAuto !== isAuto) panel.show({ current: page.entry, note: page.note, detail, isAuto }); panel.refresh(pointer);
    });
    const world = (p) => this.world(p), viewer = world(at), { ready } = page;
    if (!this.attempt(() => worn.begin())) return;
    let eyes = []; this.attempt(() => { eyes = pose.views.map((view) => ({ view, part: worn.target(view) })).filter((e) => e.part); });
    if (ready) page.renderer.fit(Math.max(...eyes.map((e) => e.part.width)), Math.max(...eyes.map((e) => e.part.height)));   // once: a change of size would stall
    for (const { view, part } of eyes) {
      const e = view.transform.matrix, p = view.projectionMatrix, target = { ...part, depth: Math.min(Math.max((p[14] - AWAY * p[10]) / AWAY, -1), 1) };   // the headset moves the picture by its depth
      const window = [(p[8] - 1) / p[0], (p[9] - 1) / p[5], 2 / p[0], 2 / p[5]], scale = this.pace.scale, isRepeat = TRY.flat && view !== eyes[0].view;
      const paint = (window, target, scale, span) => page.renderer.draw(ready, { ...page.motion.view(world(three(view.transform.position)), column(e, 0), column(e, 4), scaled(column(e, 8), -1), window, viewer), span }, [target.width, target.height].map((x) => Math.max(Math.round(x * scale), 16)), target, { time: page.clock, steps: Math.round(overrides.steps ?? 400) });
      if (ready && this.attempt(() => {
        if (isRepeat) return page.renderer.again(target);
        if (!TRY.foveate) return paint(window, target, scale);
        // The whole view coarsely, then the part straight ahead of the eye over it, on whole pixels.
        const span = [window[2] / 2, window[3] / 2], across = (k, size) => { const from = Math.round(Math.min(Math.max((-MIDDLE * span[k] - window[k]) / window[k + 2], 0), 1) * size), to = Math.round(Math.min(Math.max((MIDDLE * span[k] - window[k]) / window[k + 2], 0), 1) * size); return [from, to - from]; };
        const [x, width] = across(0, part.width), [y, height] = across(1, part.height);
        paint(window, target, scale / 2, span);
        if (width > 16 && height > 16) paint([window[0] + x / part.width * window[2], window[1] + y / part.height * window[3], width / part.width * window[2], height / part.height * window[3]], { ...target, x: part.x + x, y: part.isDownward ? part.y + part.height - y - height : part.y + y, width, height }, scale, span);
      })) seen.eyes++;
      this.attempt(() => panel.draw(target, p, view.transform.inverse.matrix));
    }
    this.attempt(() => worn.end()); if (seen.frames % 90 === 1) { const problem = worn.problem(); if (problem) seen.problems.add(problem); }
  }
}
