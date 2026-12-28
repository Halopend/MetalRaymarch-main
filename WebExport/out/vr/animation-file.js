// Reads an animation, a .threshanim file: scenes in a row, the keyframes, and the time from each to the next.
// Follows the app's AnimationTypes.swift and AnimationTransport.swift.
import { readScene, placement, normalized, SceneProblem } from './scene-file.js?v=';

const USUAL = 2;   // seconds, for a keyframe that says no time
// What fades in and out where only some keyframes have it, and the number that is its strength.
const FADING = [['glowEffect', 'intensity'], ['fogEffect', 'intensity'], ['bloomEffect', 'strength']], FAINT = 1e-5;
const lerp = (a, b, t) => a + (b - a) * t, mixed = (a, b, t) => a.map((x, k) => lerp(x, b[k], t));

/// A keyframe as a scene's file would say it.
function asScene(shared, k) {
  const of = (name) => k[name] ?? shared[name], gradient = { mappingMode: of('colorMappingMode'), repeatCount: of('gradientRepeat'), offset: of('gradientOffset'), smoothing: of('gradientSmoothing') };
  return {
    ...shared, ...k, position: [k.positionX ?? 0, k.positionY ?? 0, k.positionZ ?? 0], scale: k.scale ?? 1, fractalIterations: k.baseFractalIterations, maxRaySteps: k.baseMaxRaySteps,
    colorScheme: of('gradientPreset'), gradientState: { gradient: Object.fromEntries(Object.entries(gradient).filter(([, v]) => v != null)) },
  };
}

/// - Parameter effect: finds an effect file, as readScene asks.
/// - Returns: { name, keyframes: [{ scene, pose, seconds, easing, handle }], isLooping, mode, speed, missing }.
export async function readAnimation(body, effect) {
  if (!Array.isArray(body?.keyframes) || !body.keyframes.length || typeof (body.fractalType ?? body.baseline?.geometry?.fractalType) !== 'string') throw new SceneProblem('This is not a Threshold animation.');
  const { keyframes, baseline, ...shared } = body; shared.fractalType ??= baseline.geometry.fractalType;
  const bodies = keyframes.map((k) => asScene(shared, k));
  // An effect that only some keyframes have is there in all of them, faint where it was off, so that it fades and its shader stays one.
  for (const [name, strength] of FADING) {
    const isOn = (b) => b[name]?.enabled === true && b[name][strength] !== 0, lit = bodies.filter(isOn); if (!lit.length || lit.length === bodies.length) continue;
    bodies.forEach((b, at) => { if (isOn(b)) return; const near = lit.reduce((best, o) => Math.abs(bodies.indexOf(o) - at) < Math.abs(bodies.indexOf(best) - at) ? o : best); b[name] = { ...near[name], [strength]: FAINT }; });
  }
  const scenes = []; for (const b of bodies) scenes.push(await readScene(b, effect));
  // Gradients of different lengths blend once the shorter repeats its last color.
  const most = Math.max(...scenes.map((s) => s.palette.stops.length)); for (const s of scenes) while (s.palette.stops.length < most) s.palette.stops = [...s.palette.stops, s.palette.stops.at(-1)];
  const missing = [...new Set(scenes.flatMap((s) => s.missing))]; if (keyframes.some((k) => k.easingType === 'smooth')) missing.push('the Smooth (Spline) path, which is followed in straight pieces');
  return {
    name: body.name ?? 'Animation', isLooping: body.isLooping ?? true, mode: ['forward', 'reverse', 'pingPong'].includes(body.playbackMode) ? body.playbackMode : 'forward',
    speed: Math.min(Math.max(body.playbackSpeedOverride ?? 1, 0.1), 4), missing,
    keyframes: keyframes.map((k, at) => ({
      scene: scenes[at], seconds: k.duration > 0 ? k.duration : USUAL, easing: k.easingType ?? 'bezier', handle: k.bezierHandle ?? { cp1x: 0.42, cp1y: 0, cp2x: 0.58, cp2y: 1 },
      pose: { position: bodies[at].position, turn: normalized([k.worldRotationX ?? 0, k.worldRotationY ?? 0, k.worldRotationZ ?? 0, k.worldRotationW ?? 1]), scale: bodies[at].scale, detail: k.detailScale ?? 1 },
    })),
  };
}

/// The app's cubic Bezier easing: the curve's height where it is `t` along.
function bezier(t, { cp1x, cp1y, cp2x, cp2y }) {
  if (t <= 0) return 0; if (t >= 1) return 1; if (Math.abs(cp1x) < 0.001 && Math.abs(cp1y) < 0.001 && Math.abs(cp2x - 1) < 0.001 && Math.abs(cp2y - 1) < 0.001) return t;
  const at = (u, a, b) => 3 * (1 - u) * (1 - u) * u * a + 3 * (1 - u) * u * u * b + u * u * u; let u = t;
  for (let k = 0; k < 8; k++) { const x = at(u, cp1x, cp2x) - t, slope = 3 * (1 - u) * (1 - u) * cp1x + 6 * (1 - u) * u * (cp2x - cp1x) + 3 * u * u * (1 - cp2x); if (Math.abs(x) < 1e-7 || Math.abs(slope) < 1e-7) break; u -= x / slope; }
  return at(Math.min(Math.max(u, 0), 1), cp1y, cp2y);
}
const EASED = { linear: (t) => t, easeIn: (t) => t * t, easeOut: (t) => 1 - (1 - t) * (1 - t), easeInOut: (t) => t < 0.5 ? 2 * t * t : 1 - (-2 * t + 2) ** 2 / 2, smooth: (t) => t };
function slerp(a, b, t) {
  let d = a.reduce((s, x, k) => s + x * b[k], 0); if (d < 0) { b = b.map((x) => -x); d = -d; }
  if (d > 0.9995) return normalized(mixed(a, b, t)); const angle = Math.acos(d), s = Math.sin(angle);
  return normalized(a.map((x, k) => (x * Math.sin((1 - t) * angle) + b[k] * Math.sin(t * angle)) / s));
}

/// Where an animation is: between two keyframes, some way along.
export class Playhead {
  constructor(animation) { this.animation = animation; this.rewind(); }
  rewind() { const { mode, keyframes } = this.animation; this.from = mode === 'reverse' ? keyframes.length - 1 : 0; this.isForward = mode !== 'reverse'; this.elapsed = 0; this.isOver = false; }
  /// The keyframe after `from`, or null where an animation that does not loop ends.
  next(from, isForward) {
    const { mode, isLooping, keyframes: { length: count } } = this.animation;
    if (isForward) { if (from + 1 < count) return { to: from + 1, isForward: true }; return mode === 'pingPong' ? (from >= 1 ? { to: from - 1, isForward: false } : null) : isLooping ? { to: 0, isForward: true } : null; }
    if (from - 1 >= 0) return { to: from - 1, isForward: false }; return mode === 'pingPong' ? (from + 1 < count ? { to: from + 1, isForward: true } : null) : isLooping ? { to: count - 1, isForward: false } : null;
  }
  /// A way between two keyframes takes the time the later one says, in either direction.
  seconds(from, to) { return this.animation.keyframes[Math.max(from, to)].seconds; }
  /// Moves on by some seconds. `mayPass(from, to)` says whether the way after this one is ready; until it is, the animation waits at its end.
  advance(by, mayPass = () => true) {
    const { keyframes, speed } = this.animation; if (keyframes.length < 2 || this.isOver) return; this.elapsed += by * speed;
    for (;;) {
      const next = this.next(this.from, this.isForward); if (!next) { this.isOver = true; this.elapsed = 0; return; }
      const long = this.seconds(this.from, next.to); this.isForward = next.isForward; if (this.elapsed < long) return;
      const after = this.next(next.to, next.isForward); if (after && !mayPass(next.to, after.to)) { this.elapsed = long; return; }
      this.elapsed -= long; this.from = next.to;
    }
  }
  /// - Returns: { from, to, along }: the two keyframes it is between and how far, eased, from 0 to 1.
  get place() {
    const { keyframes } = this.animation, next = keyframes.length < 2 || this.isOver ? null : this.next(this.from, this.isForward); if (!next) return { from: this.from, to: this.from, along: 0 };
    const t = Math.min(Math.max(this.elapsed / this.seconds(this.from, next.to), 0), 1), target = keyframes[next.to];
    return { from: this.from, to: next.to, along: target.easing === 'bezier' ? bezier(t, target.handle) : (EASED[target.easing] ?? EASED.linear)(t) };
  }
}

/// The numbers of two scenes of one shape, some way from the first to the second. What is not a number stays the first's.
export function blended(a, b, t) {
  if (typeof a === 'number') return typeof b === 'number' ? lerp(a, b, t) : a;
  if (Array.isArray(a)) return Array.isArray(b) && b.length === a.length ? a.map((x, k) => blended(x, b[k], t)) : a;
  if (a && typeof a === 'object' && Object.getPrototypeOf(a) === Object.prototype && b && typeof b === 'object') { const made = {}; for (const key in a) made[key] = blended(a[key], b[key], t); return made; }
  return a;
}

/// Where the scene stands some way between two keyframes, as the app has it: the place and sizes go straight, the turn goes round.
export function standing(a, b, t) {
  return placement(mixed(a.position, b.position, t), slerp(a.turn, b.turn, t), lerp(a.scale, b.scale, t) * lerp(a.detail, b.detail, t));
}
