import { swayOf } from './sway.js?v=';
// Reads a scene the app saved (.thresh, .threshx) into what the page draws. This follows the
// engine's own reader, step for step: SceneFile.swift, TransformStep.swift, Transform.swift and
// Polytope.swift in the Threshold-engine repository. Where that reader leaves something out
// that the app gives the engine itself (EngineTrial.swift), it is noted here.
//
// A scene stands as in silence: music does not move it. What music would move is kept in `sway`, for a page that wants movement (sway.js).

// ── Three numbers, and turns. A turn is [x, y, z, w]. ──
export const add = (a, b) => a.map((x, k) => x + b[k]);
export const scaled = (a, s) => a.map((x) => x * s);
export const dot = (a, b) => a.reduce((s, x, k) => s + x * b[k], 0);
export const length = (a) => Math.sqrt(dot(a, a));
export const cross = (a, b) => [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]];
const unit = (a) => length(a) > 1e-6 ? scaled(a, 1 / length(a)) : [0, 1, 0];
const clamp = (x, a, b) => Math.min(Math.max(x, a), b);
const mix = (a, b, t) => a.map((x, k) => x + (b[k] - x) * t);
export const turnOf = (angle, axis) => [...scaled(axis, Math.sin(angle / 2)), Math.cos(angle / 2)];
export const combined = (a, b) => [...add(add(scaled(b, a[3]).slice(0, 3), scaled(a, b[3]).slice(0, 3)), cross(a, b)), a[3] * b[3] - dot(a.slice(0, 3), b.slice(0, 3))];
export const undone = (q) => [-q[0], -q[1], -q[2], q[3]];
export const turned = (q, v) => { const u = q.slice(0, 3), t = scaled(cross(u, v), 2); return add(add(v, scaled(t, q[3])), cross(u, t)); };
export const normalized = (q) => scaled(q, 1 / (length(q) || 1));
const STILL = [0, 0, 0, 1], isStill = (q) => !q[0] && !q[1] && !q[2] && q[3] === 1;
/// The rows of the matrix of a turn times a scale.
const rows = (q, s = 1) => { const c = [[1, 0, 0], [0, 1, 0], [0, 0, 1]].map((e) => scaled(turned(q, e), s)); return [0, 1, 2].map((r) => c.map((v) => v[r])); };

export class SceneProblem extends Error {}
/// Where a scene stands, as its shader has it: three rows that take a place in the room to the scene's own space.
/// - Parameter turn: the file's rotation, x y z w.
export function placement(position, turn, size) {
  const rotation = normalized(combined(turn, turnOf(-Math.PI / 2, [0, 1, 0]))); return rows(undone(rotation), 1 / size).map((r) => [...r, -dot(r, position)]);
}

// ── The mirrors of the regular solids (Polytope.swift, in three dimensions) ──
const PHI = (1 + Math.sqrt(5)) / 2;
const GROUPS = {
  tetrahedron: [[0, 1, -1], [1, -1, 0], [0, 1, 1]], cube: [[0, 0, 1], [0, 1, -1], [1, -1, 0]],
  icosahedron: [[PHI - 1, -PHI, 1], [1 - PHI, PHI, 1], [1, 1 - PHI, -PHI]],
};
for (const k in GROUPS) GROUPS[k] = GROUPS[k].map((v) => scaled(v, 1 / length(v)));
/// Corner `i` of the chamber is on every wall but `i`.
const CORNERS = Object.fromEntries(Object.entries(GROUPS).map(([name, w]) => [name, w.map((own, i) => {
  const [a, b] = w.filter((_, j) => j !== i), n = unit(cross(a, b)); return dot(n, own) < 0 ? scaled(n, -1) : n;
})]));
/// Another chamber of the icosahedron, two of whose walls stand on axes, and the way from it to the one above.
const UPRIGHT = [[0, 1, 0], [-PHI / 2, -0.5, (PHI - 1) / 2], [1, 0, 0]];
const FROM_UPRIGHT = (() => {   // the motion that takes wall to wall
  const [a, b, c] = UPRIGHT, det = dot(a, cross(b, c)), inverse = [cross(b, c), cross(c, a), cross(a, b)].map((v) => scaled(v, 1 / det));
  return [0, 1, 2].map((i) => [0, 1, 2].map((j) => GROUPS.icosahedron.reduce((s, w, k) => s + w[i] * inverse[k][j], 0)));
})();

// ── Transforms. Each is { kind, …its numbers, amount } ──
const LOOKS_ACROSS = new Set(['scaleRepeat', 'spiralRepeat']);
export const looksAcross = (t) => LOOKS_ACROSS.has(t.kind) || (t.kind === 'tiling' && !t.mirrored);
export const usesStart = (t) => t.kind === 'mandelboxStep' || (t.kind === 'bulbStep' && !t.add);
const tears = (t) => ['helix', 'ring', 'squares', 'bulbStep'].includes(t.kind) || looksAcross(t);

/// A ball with everything that this brings into a ball of radius `r`, or null when copies go on for ever.
function containerBefore(t, r) {
  if (t.kind === 'scale') return r / Math.max(Math.abs(t.scale), 1e-6);
  if (t.kind === 'similarity') return (r + length(t.move)) / Math.max(Math.abs(t.scale), 1e-6);
  if (!(t.amount > 0)) return r; if (t.amount < 1) return null;
  switch (t.kind) {
    case 'mengerFold': case 'mirrors': case 'kaleidoscope': return r;
    case 'offsetFold': return r + length(t.move);
    case 'planeFold': return r + 2 * Math.abs(t.distance);
    case 'boxFold': return t.repeats ? null : r + 2 * length(t.limit.map((x) => Math.max(x, 0.01)));
    default: return null;
  }
}

const uprights = new Map();
/// How many rounds of the third mirror reach the chamber from any other, and whether the third axis has a mirror too.
function upright(w, p, q) {
  const key = `${p},${q}`; if (uprights.has(key)) return uprights.get(key);
  const c = -w[0], s = w[1], a = w[2], b = w[3], n = [-c, a * s, b * s];
  const inside = (v) => v[0] > -1e-9 && v[1] > -1e-9 && dot(v, n) > -1e-9, name = (v) => v.map((x) => Math.round(x * 1e5) || 0).join();
  const first = unit([1, 1.3, 1.7 + (c + 1.3 * Math.abs(a) * s) / Math.max(b * s, 1e-3)]), seen = new Set([name(first)]), all = [first];
  for (let i = 0; i < all.length; i++) {
    const v = all[i];
    for (const image of [[-v[0], v[1], v[2]], [v[0], -v[1], v[2]], add(v, scaled(n, -2 * dot(v, n)))]) if (!seen.has(name(image))) { seen.add(name(image)); all.push(image); }
  }
  const third = seen.has(name([first[0], first[1], -first[2]])), signless = (v) => [Math.abs(v[0]), Math.abs(v[1]), third ? Math.abs(v[2]) : v[2]];
  const rounds = Math.max(...all.map((v) => { let x = signless(v), k = 0; while (!inside(x) && k < 64) { x = signless(add(x, scaled(n, -2 * Math.min(dot(x, n), 0)))); k++; } return k; }));
  const found = { kind: 4 * rounds + (third ? 2 : 0), wall: n }; uprights.set(key, found); return found;
}

/// The engine's shader function for a transform, and its numbers in the order that reads them.
export function packed(o) {
  const t = clamp(o.amount, 0, 1), fraction = (x) => x - Math.floor(x);
  const up = (axis) => { const n = unit(axis); return n[1] < -0.999999 ? unit([1e-3, n[1], 0]) : n; };
  const walls = (p, q) => { const s = Math.sin(Math.PI / p), c = Math.cos(Math.PI / p), a = -Math.cos(Math.PI / q) / s; return [-c, s, a, Math.sqrt(Math.max(1 - a * a, 0))]; };
  switch (o.kind) {
    case 'inversion': return ['mapInversion', [...o.centre, o.radius * o.radius, t, o.isLimited ? 20 : 1e6]];
    case 'sphereFold': return ['mapSphereFold', [o.inner ** 2, o.outer ** 2, t]];
    case 'tubeFold': return ['mapTube', [o.inner ** 2, o.outer ** 2, t, ...unit(o.axis)]];
    case 'twist': return ['mapTwist', [...unit(o.axis), o.turn]];
    case 'bend': return ['mapBend', [...unit(o.axis), Math.abs(o.turn)]];
    case 'ripple': return ['mapRipple', [...unit(o.axis), o.height, o.frequency, o.phase]];
    case 'vortex': return ['mapVortex', [...unit(o.axis), o.turn, o.radius]];
    case 'pinch': return ['mapPinch', [...o.centre, o.radius, o.strength]];
    case 'compression': return ['mapCompression', [o.radius, o.width, o.core, o.strength]];
    case 'helix': return ['mapHelix', [o.rise, o.radius, o.turn]];
    case 'ring': { const half = Math.PI / Math.max(o.copies, 1), least = Math.min(half, Math.PI / 2); return ['mapRing', [...up(o.axis), o.radius, half, Math.sin(least) / least]]; }
    case 'squares': return ['mapSquares', [...o.add, o.passes]];
    case 'bulbStep': return o.add ? ['mapBulb', [...o.add, o.power, o.limit]] : ['mapBulbStep', [o.power, o.limit]];
    case 'projection': return ['mapProjection', [Math.max(o.radius, 0), Math.min(t, 0.98)]];
    case 'boxFold': return [`mapBox<${o.repeats}>`, [...o.limit.map((x) => Math.max(x, 0.01)), t]];
    case 'mengerFold': return ['mapMenger', [t]];
    case 'offsetFold': return ['mapOffset', [...o.move, t]];
    case 'kaleidoscope': return ['mapKaleido', [Math.PI / Math.max(Math.round(o.segments), 2), o.turn, ...up(o.axis), t]];
    case 'shells': return ['mapShells', [Math.max(o.spacing, 0.1), t]];
    case 'scaleRepeat': return ['mapScaleRepeat', [Math.log(Math.max(o.ratio, 1.1)), fraction(o.phase), t]];
    case 'spiralRepeat': return ['mapSpiral', [Math.log(Math.max(o.ratio, 1.1)), fraction(o.phase), ...unit(o.axis), o.turn]];
    case 'mirrors': {
      const { p, q } = o, w = walls(p, q), short = upright(w, p, q), count = 1 + Math.trunc(2 * p * q / Math.max(4 - (p - 2) * (q - 2), 1));
      return [`mapMirrors<${short.kind}>`, [Math.cos(o.turn), Math.sin(o.turn), ...w, 0, 0, count, t, ...short.wall]];
    }
    case 'honeycomb': {
      const { p, q, r } = o, w = walls(p, q), c = Math.cos(Math.PI / r), radius = o.size * w[3] / Math.sqrt(Math.max(c * c - w[3] * w[3], 1e-9)), short = upright(w, p, q);
      return [`mapMirrors<${short.kind + 1}>`, [Math.cos(o.turn), Math.sin(o.turn), ...w, radius * c / w[3], radius, 64, t, ...short.wall]];
    }
    case 'tiling': return [`mapTiling<${o.mirrored}>`, [...o.cell.map((x) => Math.max(x, 0)), t]];
    case 'scale': return ['mapScale', [o.scale]];
    case 'similarity': if (o.scale === 1 && isStill(o.rotation)) return ['mapMove', o.move];
      return ['mapSimilarity', [...rows(o.rotation, o.scale).flatMap((r, k) => [...r, o.move[k]]), Math.max(Math.abs(o.scale), 1e-6)]];
    case 'planeFold': return ['mapPlane', [...unit(o.normal), o.distance, t]];
    case 'mandelboxStep': return ['mapStep', [o.limit, o.inner ** 2, o.outer ** 2, o.scale]];
  }
  throw new SceneProblem(`Unknown transform ${o.kind}`);
}

const make = (kind, numbers = {}, amount = 1) => ({ kind, ...numbers, amount });

/// The same chain with its scales, turns and moves gathered towards the end. (Transform.swift, `merged`)
export function merged(chain) {
  const all = []; let scale = 1, turn = STILL, move = [0, 0, 0];
  const moves = () => move.some((x) => x !== 0);
  function flush() {
    if (!isStill(turn) || (moves() && scale !== 1)) all.push(make('similarity', { scale, rotation: turn, move })); else if (moves()) all.push(make('similarity', { scale: 1, rotation: turn, move })); else if (scale !== 1) all.push(make('scale', { scale }));
    scale = 1; turn = STILL; move = [0, 0, 0];
  }
  const settle = () => { if (moves()) { all.push(make('similarity', { scale: 1, rotation: turn, move: scaled(move, 1 / scale) })); move = [0, 0, 0]; } };
  for (const o of chain) {
    const flat = isStill(turn);
    if (o.kind === 'scale' && o.scale > 0) { scale *= o.scale; move = scaled(move, o.scale); }
    else if (o.kind === 'similarity' && o.scale > 0) { scale *= o.scale; turn = combined(o.rotation, turn); move = add(scaled(turned(o.rotation, move), o.scale), o.move); }
    else if (o.kind === 'planeFold') { const n = unit(o.normal); all.push({ ...o, normal: turned(undone(turn), n), distance: (o.distance - dot(n, move)) / scale }); }
    else if (o.kind === 'offsetFold' && flat) { all.push({ ...o, move: scaled(add(move, o.move), 1 / scale) }); move = [0, 0, 0]; }
    else if (['mengerFold', 'kaleidoscope', 'mirrors'].includes(o.kind) && flat) { settle(); all.push(o); }
    else if (o.kind === 'boxFold' && flat && Math.min(...o.limit.map((x) => Math.max(x, 0.01) / scale)) >= 0.01) { settle(); all.push({ ...o, limit: o.limit.map((x) => Math.max(x, 0.01) / scale) }); }
    else if (o.kind === 'tiling' && o.mirrored && flat) { settle(); all.push({ ...o, cell: o.cell.map((x) => Math.max(x, 0) / scale) }); }
    else { flush(); all.push(o); }
  }
  flush(); return all;
}

/// One step of the app's list as the engine's transforms, or null when it has none. (TransformStep.swift)
function transforms(o) {
  const whole = (kind, numbers) => [make(kind, numbers)], made = (kind, numbers) => [make(kind, numbers, o.strength)], { p1, p2, axis, strength } = o;
  const p = Math.trunc(Math.max(Math.round(p1), 2)), q = Math.trunc(Math.max(Math.round(p2), 2)), rad = Math.PI / 180, share = clamp(strength, 0, 1);
  const begun = (radius, rings) => { const start = Math.max(radius, 0.05); return start === 1 ? rings : [make('scale', { scale: 1 / start }), ...rings, make('scale', { scale: start })]; };
  switch (o.kind) {
    case 0: return strength > 0 ? whole('twist', { axis, turn: (p2 > 0.5 ? -1.5 : 1.5) * strength }) : [];
    case 1: return strength > 0 ? whole('bend', { axis, turn: 1.5 * strength }) : [];
    case 2: return [[1, 0, 0], [0, 1, 0], [0, 0, 1]].map((normal, k) => make('planeFold', { normal, distance: 0 }, share * clamp(axis[k], 0, 1)));
    case 3: return made('boxFold', { limit: scaled(axis, Math.max(p1, 0.01)), repeats: p2 > 0.5 });
    case 4: { const inner = Math.max(p1, 0.01); return made('sphereFold', { inner, outer: Math.max(p2, inner + 0.01) }); }
    case 5: return made('inversion', { centre: axis, radius: Math.max(p1, 0.05), isLimited: true });
    case 6: return made('kaleidoscope', { segments: p1, turn: p2 * rad, axis });
    case 7: return whole('ripple', { axis, height: Math.max(strength, 0), frequency: Math.max(p1, 0.01), phase: p2 * rad });
    case 8: { const inner = Math.max(p1, 0.05); return made('tubeFold', { inner, outer: Math.max(p2, inner + 0.05), axis }); }
    case 9: return p2 === 0 ? made('shells', { spacing: p1 }) : null;
    case 10: return begun(axis[0], made('scaleRepeat', { ratio: p1, phase: p2 }));
    case 11: {
      if (2 * (p + q) <= p * q) return null;
      const r = Math.trunc(Math.max(Math.round(axis[0]), 0)), size = axis[1] > 0 ? axis[1] : 1, turn = axis[2];
      if (r < 3 || p < 3 || q < 3) return made('mirrors', { p, q, turn });
      const a = Math.cos(Math.PI / q) / Math.sin(Math.PI / p), c = Math.cos(Math.PI / r);
      if (c * c > 1 - a * a + 1e-6) return made('honeycomb', { p, q, r, size, turn });
      return c * c < 1 - a * a - 1e-6 ? made('mirrors', { p, q, turn }) : null;
    }
    case 12: return made('planeFold', { normal: axis, distance: p1 });
    case 13: return made('mengerFold');
    case 14: { const size = Math.max(p1, 0.05); return made('tiling', { cell: axis.map((s) => s < 0.05 ? 0 : Math.max(size * s, 0.05)), mirrored: p2 > 0.5 }); }
    case 15: return made('scale', { scale: strength });
    case 16: return made('offsetFold', { move: axis });
    case 17: { const outer = Math.max(axis[0], 0.05); return made('mandelboxStep', { limit: Math.max(p1, 0.01), inner: Math.min(Math.max(p2, 0.01), 0.99 * outer), outer, scale: strength }); }
    case 18: return made('mirrors', { p: 5, q: 3, turn: axis[2] });
    case 19: return whole('compression', { radius: Math.max(p1, 0.1), width: clamp(p2, 0.02, 0.12), core: clamp(axis[0], 0.05, 0.95), strength: Math.max(strength, 0) });
    case 20: return whole('similarity', { scale: 1, rotation: turnOf(strength * rad, unit(axis)), move: [0, 0, 0] });
    case 21: return whole('similarity', { scale: 1, rotation: STILL, move: scaled(axis, share) });
    case 22: return whole('vortex', { axis, turn: strength * rad, radius: Math.max(p1, 0.05) });
    case 23: return begun(o.p3, made('spiralRepeat', { ratio: p1, phase: p2, axis, turn: strength * rad }));
    case 24: return whole('squares', { add: [p1, p2], passes: clamp(Math.floor(strength + 0.5), 0, 16) });
    case 25: return whole('pinch', { centre: axis, radius: Math.max(p1, 0.05), strength });
    case 26: return whole('helix', { rise: Math.max(p1, 0.05), radius: Math.max(p2, 0), turn: strength * rad });
    case 27: return strength >= 2 && strength === Math.round(strength) ? whole('bulbStep', { power: strength, limit: Math.max(p1, 1.5), add: p2 > 0.5 ? axis : null }) : null;
    case 28: return strength > 0 ? whole('ring', { axis, radius: strength, copies: Math.trunc(Math.max(Math.round(p1), 1)) }) : [];
    case 29: {
      const half = (strength - 360 * Math.round(strength / 360)) * Math.PI / 360, s = Math.sin(half), n = unit(axis), radius = Math.max(p1, 0.05);
      return Math.abs(s) <= 1e-3 ? [] : [make('inversion', { centre: scaled(n, radius * Math.cos(half) / s), radius: radius / Math.abs(s), isLimited: false }), make('similarity', { scale: -1, rotation: turnOf(Math.PI, n), move: [0, 0, 0] })];
    }
    case 30: {
      const g = o.mobius; if (!g || !g.scale || !Number.isFinite(g.scale)) return null;
      const centre = g.inverts ? g.centre : [0, 0, 0], rotation = turnOf(g.degrees * rad, unit(g.axis));
      const place = make('similarity', { scale: g.scale, rotation, move: add(g.move, scaled(turned(rotation, centre), -g.scale)) });
      return g.inverts ? [make('inversion', { centre, radius: g.radius, isLimited: g.limitsStretch }), place] : [place];
    }
    default: return null;
  }
}

/// All steps in order, with their groups written out, and how many of them the engine lacks.
function chainOf(ops) {
  const three = (a, usual) => a?.length === 3 ? a : usual, late = { 2: [1, 1, 1], 3: [1, 1, 1], 5: [0, 0, 0], 6: [0, 1, 0], 10: [1, 1, 0], 14: [1, 1, 1], 17: [1, 1, 1], 18: [0, 0, 0] };
  const steps = ops.filter((o) => (o.isEnabled ?? true) && (o.groupEnabled ?? true)).map((o) => {
    const p2 = o.type === 6 ? o.kaleidoscopeRotationDegrees ?? 0 : o.type === 9 ? o.shellOffset ?? 0 : o.type === 10 || o.type === 14 ? o.control2 ?? 0 : o.p2, g = o.mobius;
    return { kind: o.type, strength: o.strength, p1: o.p1, p2, p3: o.initialRadius ?? 1, axis: late[o.type] ? three(o.controlAxis, late[o.type]) : three(o.axis, [0, 1, 0]),
      mobius: g && { inverts: g.inverts ?? false, limitsStretch: g.limitsStretch ?? true, scale: g.scale ?? 1, radius: g.radius ?? 1, centre: three(g.centre, [0, 0, 0]), move: three(g.move, [0, 0, 0]), axis: three(g.rotationAxis, [0, 1, 0]), degrees: g.rotationDegrees ?? 0 },
      group: o.groupID ?? null, passes: o.groupIterations ?? 1, addsStart: (o.groupMode ?? 'repeatOutput') !== 'repeatOutput' };
  });
  const all = []; let missing = 0;
  for (let i = 0; i < steps.length;) {
    let j = i + 1; const { group } = steps[i]; if (group) while (j < steps.length && steps[j].group === group) j++;
    const passes = group ? Math.max(steps[i].passes, 1) : 1, read = steps.slice(i, j).map(transforms);
    if (read.includes(null) || (group && (steps[i].addsStart || (all.length && read.flat().some(usesStart)))) || passes * (j - i) > 96) missing += j - i;
    else for (let k = 0; k < passes; k++) all.push(...read.flat());
    i = j;
  }
  return { all, missing };
}

/// One of the app's plain solids, alone or repeated, at the engine's size, and the scale to its own.
function solid(values, copies) {
  const lost = new Set(values[3] > 0.5 ? ['Hollow'] : []), reach = 0.85065080835204 * Math.sqrt(15 - 6 * Math.sqrt(5));
  const shape = (kind, a, b) => {
    const size = Math.max(a, 0.001);
    switch (kind) {
      case 'sphere': case 'mandelboxSeed': case 'mandelbulbSeed': return { corner: null, size };
      case 'box': return b <= 0 ? { group: 'cube', corner: 2, size: size * Math.sqrt(3) } : null;
      case 'octahedron': return { group: 'cube', corner: 0, size }; case 'rhombicDodecahedron': return { group: 'cube', corner: 1, size };
      case 'tetrahedron': return { group: 'tetrahedron', corner: 2, size: size * Math.sqrt(3) };
      case 'dodecahedron': return { group: 'icosahedron', corner: 0, size: size * reach }; case 'icosahedron': return { group: 'icosahedron', corner: 2, size: size * reach };
      default: return null;
    }
  };
  const kind = { 0: 'sphere', 1: 'box', 3: 'octahedron', 4: 'mandelboxSeed', 10: 'tetrahedron', 11: 'icosahedron', 12: 'dodecahedron', 13: 'mandelbulbSeed', 23: 'rhombicDodecahedron' }[Math.round(values[0])];
  const first = kind && shape(kind, values[1], values[2]); if (!first) throw new SceneProblem(`The engine has no formula for this scene's plain solid (${Math.round(values[0])}).`);
  // Each frame: the mirrors it folds by, its shape (a ball, a solid's corner, or not drawn), its size and where its copies sit.
  const frames = [{ ...first, drawn: true }], levels = [];
  if (copies) {
    const rules = copies.rules ?? [], last = Math.ceil(copies.levels), from = Math.min(copies.showFrom ?? 0, last), rule = (k) => rules[k] ?? {}, isDrawn = (k) => k >= from && (rule(k).mode ?? 'draw') === 'draw';
    frames[0].drawn = isDrawn(0);
    if (copies.isKepler) lost.add("Kepler's solids"); if (copies.levels !== last) lost.add('a part-grown level'); if (frames[0].drawn && rule(0).colour != null) lost.add("a level's own colour");
    for (let k = 1; k <= last; k++) {
      const r = rule(k); if (r.mode === 'skip') continue; if (isDrawn(k) && r.colour != null) lost.add("a level's own colour");
      const [group, places] = { tetrahedron: ['tetrahedron', [0, 1, 2]], cube: ['cube', [0, 1, 2]], octahedron: ['cube', [2, 1, 0]], icosahedron: ['icosahedron', [0, 1, 2]], dodecahedron: ['icosahedron', [2, 1, 0]] }[r.polytope ?? copies.polytope] ?? [];
      const place = ['corners', 'edges', 'faces'].indexOf(r.position ?? copies.position); if (!group || place < 0) { lost.add(`copies on a ${r.polytope ?? copies.polytope}`); break; }
      if ((r.turn ?? copies.turn ?? 0) !== 0) lost.add('turned copies'); if ((r.tilt ?? copies.tilt ?? 0) !== 0) lost.add('tilted copies');
      if (isDrawn(k) && frames.some((f) => f.drawn)) { if ((r.blend ?? copies.blend ?? 0) !== 0) lost.add('blended copies'); if (r.combine && r.combine !== 'add') lost.add(`a level that ${r.combine}s`); }
      let own = first; if (r.shape) { own = shape(r.shape.kind, r.shape.a ?? 1, r.shape.b ?? 0) ?? (lost.add(`a level made of a ${r.shape.kind}`), first); }
      levels.push({ group, corner: places[place], ratio: (r.size ?? copies.size) * own.size / frames.at(-1).size, gap: r.gap ?? copies.gap ?? 0 }); frames.push({ ...own, drawn: isDrawn(k) });
    }
  }
  const groupOf = (k) => levels.length ? levels[Math.min(k, levels.length - 1)].group : first.group ?? 'cube';
  const face = (k) => { const f = frames[k]; if (f.corner === null) return null; const c = CORNERS[groupOf(k)], normal = c[f.corner]; return { normal, height: Math.min(...c.map((v) => dot(v, normal))) }; };
  frames.forEach((f, k) => { if (f.group && f.group !== groupOf(k)) lost.add('a solid on a polytope with other mirrors'); });
  const outwards = (k, direction) => {
    const plane = face(k); if (!plane) return 1; let u = direction, moved = true;
    while (moved) { moved = false; for (const w of GROUPS[groupOf(k)]) { const a = dot(u, w); if (a < -1e-12) { u = add(u, scaled(w, -2 * a)); moved = true; } } }
    return plane.height / dot(u, plane.normal);
  };
  for (const [k, l] of levels.entries()) { const site = CORNERS[l.group][l.corner]; l.distance = (outwards(k, site) + l.ratio * outwards(k + 1, scaled(site, -1))) * (1 + l.gap); l.site = scaled(site, l.distance); }
  const around = levels.reduceRight((r, l) => Math.max(1, l.distance + l.ratio * r), 1), groups = new Set(levels.map((l) => l.group).concat(levels.length ? [] : [groupOf(0)]));
  if (groups.has('icosahedron') && groups.has('tetrahedron')) lost.add('an icosahedron with a tetrahedron');
  return {
    shape: { frames: frames.map((f, k) => ({ group: groupOf(k), face: face(k), drawn: f.drawn, link: levels[k] ?? null })), around, upright: { wall: UPRIGHT[1], back: FROM_UPRIGHT } },
    last: [groups.has('icosahedron') ? make('similarity', { scale: 1 / first.size, rotation: turnOf(Math.PI / 2, [0, 0, 1]), move: [0, 0, 0] }) : make('scale', { scale: 1 / first.size })], lost: [...lost],
  };
}

// The app's gradients by name, for scenes from before they carried their own. (GradientColorSystem.swift)
const GRADIENTS = {
  classic: [[0.05, 0.02, 0.02, 0], [1, 0.1, 0.1, 0.25], [0.2, 0.4, 0.9, 0.5], [1, 0.8, 0, 0.75], [0, 0.2, 0.8, 1]],
  ocean: [[0, 0.05, 0.15, 0], [0, 0.3, 1, 0.3], [0, 0.9, 0.8, 0.6], [0.4, 1, 1, 1]], fire: [[0.1, 0, 0, 0], [0.8, 0.1, 0, 0.25], [1, 0.4, 0, 0.5], [1, 0.8, 0.1, 0.75], [1, 1, 0.5, 1]],
  forest: [[0.05, 0.1, 0.02, 0], [0.1, 0.8, 0.2, 0.3], [0.6, 0.4, 0.1, 0.6], [0.8, 1, 0.2, 1]], nebula: [[0.05, 0, 0.1, 0], [0.6, 0, 1, 0.25], [1, 0.2, 0.6, 0.5], [0.2, 0.6, 1, 0.75], [0.8, 0.1, 0.9, 1]],
  mono: [[0.02, 0.02, 0.03, 0], [0.5, 0.5, 0.55, 0.5], [1, 1, 0.95, 1]], aurora: [[0, 0.1, 0.05, 0], [0, 1, 0.4, 0.25], [0, 0.6, 1, 0.5], [0.8, 0.2, 1, 0.75], [0, 0.9, 0.7, 1]],
  volcanic: [[0.02, 0.01, 0.01, 0], [0.05, 0.02, 0.02, 0.3], [1, 0.3, 0, 0.6], [1, 0.8, 0.1, 0.85], [0.8, 0.1, 0, 1]], rainbow: [[1, 0, 0, 0], [1, 0.5, 0, 0.167], [1, 1, 0, 0.333], [0, 1, 0, 0.5], [0, 0.5, 1, 0.667], [0.5, 0, 1, 0.833], [1, 0, 0.5, 1]],
  infrared: [[0, 0, 0, 0], [0.2, 0, 0.5, 0.25], [1, 0, 0, 0.5], [1, 0.8, 0, 0.75], [1, 1, 1, 1]], twilight: [[0, 0, 0.1, 0], [0.2, 0.1, 0.5, 0.3], [0.8, 0.3, 0.4, 0.5], [1, 0.6, 0.2, 0.7], [1, 0.9, 0.5, 1]],
};

const FRACTALS = { kleinian: 'Kleinian', mandelbox: 'Mandelbox', theliPseudoKleinian: 'Theli Pseudo Kleinian', mandelbulb: 'Mandelbulb', menger: 'Menger Sponge', quaternionJulia: 'Quaternion Julia', octahedron: 'Octahedron', mengerSphere: 'Menger Sphere' };
const FOG = 'threshold.atmosphere.fog', GLOW = 'threshold.atmosphere.glow', SIMPLE = 'threshold.surface.simple', CEL = 'threshold.surface.celShading';

// The app's two filters over the finished picture. (ConvolutionEffect, EdgeDetectionEffect and ConvolutionTapFilter.swift)
/// How much of each pixel around it a pixel takes: [x, y, one weight for each of 1 or 4 places inside the pixel].
function kernelOf(e, lost) {
  if (!(e?.strength > 0.001)) return null;
  const size = e.kernelSize ?? 3, half = (size - 1) / 2, corner = e.symmetric ? half + 1 : size, given = (e.kernelText ?? '0 -1 0 -1 5 -1 0 -1 0').split(/[\s,;]+/).filter(Boolean).map(Number);
  if ((e.mode ?? 'kernel') !== 'kernel' || (e.combine ?? 'sum') !== 'sum') { lost.push('its kind of Convolution'); return null; }
  if (!(size >= 1 && size <= 15 && size % 2) || given.length !== corner * corner || !given.every(Number.isFinite)) return null;   // the app leaves it out too
  const at = (k) => e.symmetric ? Math.min(k, size - 1 - k) : k, whole = given.length && Array.from({ length: size * size }, (_, i) => given[at(Math.floor(i / size)) * corner + at(i % size)]);
  const total = whole.reduce((a, b) => a + b, 0), share = e.normalizeWeights && Math.abs(total) > 1e-6 ? 1 / total : 1, spacing = clamp(e.sampleSpacing ?? 1, 0.5, 2), soft = clamp(e.smoothing ?? 0, 0, 1) / 2, spread = clamp(e.antiAliasing ?? 0, 0, 1) / 4;
  const places = spread ? [[-1, -1], [1, -1], [-1, 1], [1, 1]].map((v) => scaled(v, spread)) : [[0, 0]], reads = soft ? [[-1, -1], [1, 1], [-1, 1], [1, -1]].map((v) => scaled(v, soft)) : [[0, 0]], taps = new Map();
  places.forEach((place, j) => whole.forEach((weight, i) => { if (weight) for (const read of reads) {
    const [x, y] = [(i % size - half) * spacing + place[0] + read[0], (Math.floor(i / size) - half) * spacing + place[1] + read[1]], [a, b] = [Math.floor(x), Math.floor(y)];
    for (const [dx, dy] of [[0, 0], [1, 0], [0, 1], [1, 1]]) {
      const part = (dx ? x - a : 1 - x + a) * (dy ? y - b : 1 - y + b); if (!part) continue;
      const key = `${a + dx},${b + dy}`; if (!taps.has(key)) taps.set(key, [a + dx, b + dy, ...places.map(() => 0)]); taps.get(key)[2 + j] += weight * share * part / reads.length;
    }
  } }));
  return { strength: Math.min(e.strength, 1), taps: [...taps.values()], places: places.length };
}
function outlineOf(e) {
  if (!(e?.strength > 0.001)) return null; const threshold = clamp(e.threshold ?? 0.12, 0, 0.25);
  return { strength: Math.min(e.strength, 1), radius: Math.round(clamp(e.windowRadius ?? 1, 1, 3)) * clamp(e.sampleSpacing ?? 1, 0.5, 2), threshold, end: threshold + clamp(e.softness ?? 0.08, 0.001, 0.15), smoothing: clamp(e.smoothing ?? 0.5, 0, 1), antiAliasing: clamp(e.antiAliasing ?? 0.5, 0, 1) };
}

/// Scenes are gzipped, or plain JSON.
export async function unpack(buffer) {
  const bytes = new Uint8Array(buffer);
  const text = bytes[0] === 0x1f && bytes[1] === 0x8b ? await new Response(new Blob([bytes]).stream().pipeThrough(new DecompressionStream('gzip'))).text() : new TextDecoder().decode(bytes);
  try { return JSON.parse(text); } catch { throw new SceneProblem('This is not a Threshold scene.'); }
}

/// - Parameter effect: finds a `.threshfx` file, by `{ id, name, kind }`. What it gives is an EffectFile.
export async function readScene(body, effect) {
  if (typeof body?.fractalType !== 'string' || body.position?.length !== 3) throw new SceneProblem('This is not a Threshold scene.');
  let kind = body.fractalType, lost = [], given = [...(body.formulaParamValues ?? [])];
  let projects = body.sphereProjectionEnabled === true, blend = body.sphereProjectionBlend, ball = body.sphereProjectionRadius, box = [body.minDistance ?? given[0] ?? 0.8, body.foldingLimit ?? given[1] ?? 1, body.sphereRadius ?? given[2] ?? 0.5, body.fractalScale ?? 2.8];
  // A retired kind: a Mandelbox drawn towards a ball. (FractalPreset.swift)
  if (kind === 'mandelboxSphereProjection') { kind = 'mandelbox'; if (body.sphereProjectionEnabled == null && blend == null && ball == null && given.length > 5) { projects = true; [blend, ball] = [given[4], given[5]]; box = given.slice(0, 4); } }
  // The app draws from 3 in front of the origin, looking down -z, 60 degrees high.
  const position = body.position, eye = [0, 0, 3], size = body.scale * (body.detailScale ?? 1), away = length(add(eye, scaled(position, -1)));
  const rotation = normalized(combined([body.worldRotationX ?? 0, body.worldRotationY ?? 0, body.worldRotationZ ?? 0, body.worldRotationW ?? 1], turnOf(-Math.PI / 2, [0, 1, 0])));
  const isEndless = kind === 'kleinian' || kind === 'theliPseudoKleinian', floor = isEndless ? 0.02 : 0.15, near = isEndless ? 24 : 12;
  let far = Math.min(isEndless ? 420 : 80, near / Math.max(Math.min(size, body.scale), floor));
  if (size < floor) far = Math.max(far, Math.min(880, (away + near) / Math.max(size, 1e-4)));
  far = Math.max(far, 4); if (!isEndless) far = Math.max(far, (away + near) / size);
  const around = away / size + far, toBall = projects ? blend ?? 0 : 0; ball ??= 1;
  if (kind === 'mandelbox') given = [...box, toBall, ball];

  let formula = null, repeat = null, last = [], container = around;
  if (kind === 'constructionPrimitive') {
    if (given.length < 4) throw new SceneProblem('This scene does not say which solid it is.');
    const copies = (body.sceneState?.geometry?.primitiveRepeats ?? []).find((c) => c.isEnabled ?? true); ({ shape: repeat, last, lost } = solid(given, copies));
    if (body.sceneState?.geometry?.scenePrimitives?.length) lost.push('added objects');
  } else {
    const own = kind === 'custom' ? body.embeddedFormula : { name: FRACTALS[kind] }; if (!own?.name) throw new SceneProblem(`There is no formula for this scene's fractal (${kind}).`);
    formula = await effect({ ...own, kind: 'fractal' }); if (!formula) throw new SceneProblem(`There is no formula for this scene's fractal (${own.name}).`);
  }
  const { all, missing } = chainOf(body.spaceWarpOps ?? []); if (missing) lost.push(`${missing} space transform${missing === 1 ? '' : 's'}`);
  const chain = merged([...(toBall > 0 && kind !== 'mandelbox' ? [make('projection', { radius: ball }, toBall)] : []), ...all, ...last]);
  if (chain.length || repeat) {
    const own = repeat ? repeat.around : around; let whole = own; for (const t of [...chain].reverse()) if (whole !== null) whole = containerBefore(t, whole);
    container = Math.min(around, whole === null ? around : 1.001 * whole);
  }
  let clearing = null;
  if (body.safetyBubbleEnabled === true) {
    const radius = body.safetyBubbleRadius ?? 1.8, fades = body.safetyBubbleFadeEnabled ?? true;
    if (radius > 0) clearing = { radius, squareness: clamp(body.safetyBubbleShape ?? 0, 0, 6), fade: fades ? (body.safetyBubbleFadeWidth ?? 0.1) * Math.min(radius / 0.5, 1) : 0, strength: clamp(body.safetyBubbleBlend ?? 0.5, 0, 1) };
  }
  // The solid a scene is cut to. The engine's reader leaves it out; the app gives it to the engine like this.
  let bounds = null;
  if (body.boundingShapeEnabled === true && body.boundingShapeRadius > 0) {
    const mode = body.boundingShapeFogMode ?? 0, depth = mode === 2 ? clamp(body.boundingShapeShadowDepth ?? 0.35, 0.02, 0.95) : mode === 1 ? 0.35 : 0, radius = body.boundingShapeRadius * size;
    bounds = { centre: position, radius, shape: body.boundingShapeType ?? 0, fade: depth * radius };
  }

  // Lights and colours, with the app's own numbers for them. What a file leaves out takes the value the app gives it.
  const on = (e) => e?.enabled === true ? e : null, tint = (e, usual) => [e.colorRed ?? usual[0], e.colorGreen ?? usual[1], e.colorBlue ?? usual[2]], act = (v) => turned(rotation, v), g = body.gradientState?.gradient ?? {};
  const direction = (azimuth, elevation) => { const a = azimuth * Math.PI / 180, e = elevation * Math.PI / 180; return [Math.sin(a) * Math.cos(e), Math.sin(e), Math.cos(a) * Math.cos(e)]; };
  let stops = (g.stops ?? []).filter((s) => s.color?.length === 3).slice(0, 8).map((s) => [...s.color, s.position]).sort((a, b) => a[3] - b[3]); if (!stops.length) stops = GRADIENTS[body.colorScheme] ?? GRADIENTS.classic;
  const vibrance = body.colorSchemeVibrance ?? 0.8, softness = clamp(body.lightingSoftness ?? 0.35, 0, 1), soft = [0.3235, 0.0924, 0.2773], lights = body.lights;
  let sun = mix(mix(soft, [0.7420, 0.2119, 0.6360], vibrance), soft, softness);
  if (lights?.sunAzimuth != null && lights.sunElevation != null && (lights.sunAzimuth !== 49.399 || lights.sunElevation !== 12.234)) sun = scaled(direction(lights.sunAzimuth, lights.sunElevation), length(sun));
  let spot = [2, 1.5, 2], bright = 1; const start = 15;
  switch (body.lightingMode) {   // where the moving and musical lights stand at the start, in silence
    case 'audioReactive': spot = [1.5, 1, 1.5]; bright = 0.5; break;
    case 'visualizer': spot = [2 * Math.sin(1.5 * start), 1, 2 * Math.cos(1.5 * start)]; bright = 0.3; break;
    case 'animated': spot = [-0.78 + 3 * Math.sin(2.14 * 15.03), 0.05 + 2.5 * Math.sin(0.942 * 15.03 + 1.3), 0.05 + 3.5 * Math.cos(3.594 * 15.03)]; bright = 0.9; break;
    default: if (lights?.spotAzimuth != null && lights.spotElevation != null && (lights.spotAzimuth !== 45 || lights.spotElevation !== 27.938)) spot = scaled(direction(lights.spotAzimuth, lights.spotElevation), length(spot));
  }
  const intensity = 0.7 + 0.5 * vibrance, bloom = on(body.bloomEffect), cycle = on(body.gradientCycleEffect), hue = on(body.hueRotationEffect);
  const palette = {
    stops, mapping: g.mappingMode ?? 5, repeats: g.repeatCount ?? 1, offset: g.offset ?? 0, smoothing: g.smoothing ?? 1, loops: body.gradientCycleEffect ? body.gradientCycleEffect.mirrorLoop ?? true : true,
    mix: body.colorMix ?? 0.5, passes: Math.max(Math.trunc(body.colorIterations ?? 8), 1), corners: body.aoStrength ?? 0, sun: act(sun), sunStrength: (0.15 + 0.05 * softness) * (lights?.sunStrength ?? 1),
    spot: add(position, scaled(act(spot), size)), spotWarmth: lights?.spotWarmth ?? 0, spotSize: lights?.spotSize ?? 0.35, sunLevel: lights?.sunStrength ?? 1, spotStrength: bright * (intensity + (1 - intensity) * softness) * (body.spotlightBrightness ?? 1),
    shininess: 20 + 90 * (1 - softness), bloom: bloom ? tint(bloom, [1, 0.96, 0.88]) : [1, 1, 1], bloomStrength: bloom ? bloom.strength ?? 0.2 : 0, bloomPassing: bloom ? on(body.glowEffect)?.intensity ?? 0 : 0,
    cycling: cycle ? cycle.speed ?? 0.1 : 0, hueSpeed: hue ? hue.speed ?? 0.1 : 0, hueAmount: hue ? hue.intensity ?? 0.5 : 0, saturation: body.colorSchemeSaturation ?? 1.7, pulseAmount: body.pulseEffect?.enabled ? body.pulseEffect.amount ?? 0 : 0, pulseRate: (body.pulseEffect?.speed ?? 1) * (body.lightVariationRate ?? 1), contrast: body.colorSchemeContrast ?? 1, gamma: body.colorSchemeGamma ?? 1, vibrance,
    shadows: body.colorSchemeShadows ?? 0, highlights: body.colorSchemeHighlights ?? 0, curve: body.colorSchemeCurve ?? 0, tonemap: body.tonemapStrength ?? 0, vignette: body.sceneState?.color?.vignetteStrength ?? 1,
  };

  // Fog and glow are files too, in the order the app applies them, then the scene's own atmospheres.
  const atmospheres = [], own = body.surfaceEffect;
  async function air(wanted, values) { const file = await effect({ ...wanted, kind: 'atmosphere' }); if (file) atmospheres.push({ file, values: file.values(values) }); else lost.push(wanted.name ?? 'its atmosphere'); }
  const fog = body.fogEffect && (body.fogEffect.enabled ?? true) ? body.fogEffect : null, density = fog ? (fog.intensity ?? 0.32) * clamp(size, 1e-4, 1) : 0, glow = on(body.glowEffect);
  const fogStart = fog?.rangeStart ?? 0.75, fogRate = 4.5 / Math.max((fog?.rangeEnd ?? 3) - fogStart, 0.05);   // as in Fog.threshfx
  if (fog) await air({ id: FOG, name: 'Fog' }, [density, ...tint(fog, [0.01, 0.015, 0.02]), fog.rangeStart, fog.rangeEnd]);
  if (glow?.intensity > 0) await air({ id: GLOW, name: 'Glow' }, [glow.intensity, ...tint(glow, [0.95, 0.97, 1])]);
  if (own?.atmosphere) await air(own.atmosphere, own.atmosphereValues);
  for (const more of own?.moreAtmospheres ?? []) await air(more.effect, more.values);
  let surface = null; const wanted = own?.effect ? [own.effect, own.parameterValues, own.useSceneColors ?? true] : !own && body.lightingMode === 'simple' ? [{ id: SIMPLE, name: 'Simple' }, [body.simpleAmbientFill ?? 0.16], false]
    : body.cellShadingEnabled ? [{ id: CEL, name: 'Cel Shading' }, [body.cellShadingLevels ?? 4], true] : null;
  if (wanted) { const file = await effect({ ...wanted[0], kind: 'surface' }); if (file) surface = { file, values: file.values(wanted[1]), usesSceneColors: wanted[2] }; else lost.push(wanted[0].name ?? 'its surface effect'); }

  if (body.sphericalInversionMode && body.sphericalInversionMode !== 'off') lost.push('Spherical Inversion'); if (body.boundToSpaceEnabled) lost.push('Bound to Space');
  const kernel = kernelOf(on(body.convolutionEffect), lost), outline = outlineOf(on(body.edgeDetectionEffect));
  if (body.linearRailEffect?.enabled && body.linearRailEffect.amplitude) lost.push('Linear Rail');
  const looseness = 1 / Math.max(size, 1) * Math.max(1, 0.15 / Math.max(size, 1e-4)), steps = chain.length ? null : formula?.steps;
  return {
    name: body.name ?? 'Scene', position, rotation, size, container, far: far * size, clearing, bounds, palette, kernel, outline, atmospheres, surface, missing: lost,
    formula, parameters: formula ? formula.values(given) : [], held: formula ? formula.held.map((h) => { const values = h.indices.map((k) => formula.values(given)[k]); return { ...h, values, aim: values, initial: values }; }) : [], iterations: Math.max(Math.trunc(body.fractalIterations ?? formula?.iterations ?? 8), 2), repeat, transforms: chain, isMoved: chain.length > 0 || missing > 0, tears: chain.some(tears) || !!formula?.tears,
    // A formula that says how its rays step gets the app's own steps, which its look was made with.
    steps: steps && { start: steps.start * Math.min(looseness, 1) * size, floor: steps.floor * looseness * size, slope: steps.slope * looseness, count: Math.trunc(body.maxRaySteps ?? 100) },
    hitSize: body.sceneState?.quality?.hitDistance ?? 0.5, castsShadows: body.withoutShadows !== true, countedSteps: Math.max(body.maxRaySteps ?? 100, 1), nearnessFade: glow?.fadesWithFog ? density * fogRate / 2 : 0, nearnessClear: fogStart * fogRate,
    rows: rows(undone(rotation), 1 / size).map((r) => [...r, -dot(r, position)]),
    sway: formula ? swayOf(body, formula, formula.values(given)) : null,
  };
}
