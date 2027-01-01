// Writes the WGSL of the engine's GPU stages for one scene.
//
// The scene's own part (its formula, transforms, surface and atmospheres) is Metal from its files. It goes through the
// viewer's translator and naga, as on vr/webgpu/, but only as functions to call. The stages around it are written here, in
// WGSL, in the order of the Mac's engine:
//
//   clear    how far whole blocks of rays are free, 16 and then 4 pixels wide
//   march    where each ray lands
//   nearby   for the rays that landed: the direction the surface faces, its orbit, dark corners and shadows
//   look     the colour of a pixel, from what the stages before wrote down
//   between  (engine.js) fills a pixel from the four around it where they agree, and lists it where they do not
//   filter   the app's Convolution and Edge Detection, where a scene has them
//   show     the picture on the page's canvas
//
// `march`, `nearby` and `look` run twice: on every second pixel each way, and then on the list, as many as it holds.
//
// `march` and `nearby` are one module, the shape, and `look` another, so that a new look never compiles the shape again.
// The numbers a person moves are read from buffers, not written into the text: moving one compiles nothing.
import { Translation, SUPPORT, literal } from '../vr/metal.js?v=';
import { airMetal, distanceOf, filterFor, surfaceMetal } from '../vr/shader.js?v=';

const KEYS = 'xyzw', BLOCKS = [0, 1, 2, 3];
/// Four vec4s under one name, as 16 numbers a slider can move.
const loose = (name) => `uniform vec4 ${BLOCKS.map((k) => `${name}${'abcd'[k]}`).join(', ')};\n`;
const live = (name) => new Map(Array.from({ length: 16 }, (_, k) => [k, `${name}${'abcd'[k >> 2]}.${KEYS[k & 3]}`]));
/// Where those 16 numbers go.
export const spread = (name, values) => Object.fromEntries(BLOCKS.map((k) => [`${name}${'abcd'[k]}`, Array.from({ length: 4 }, (_, j) => values[4 * k + j] ?? 0)]));

/// What a frame is drawn with. `f32`s and `vec`s in the order of `VIEW_FIELDS`, which fills them.
const VIEW = `
struct View {
  eye: vec4f, right: vec4f, up: vec4f, forward: vec4f, window: vec4f, viewer: vec4f, clearing: vec4f, sun: vec4f, spot: vec4f,
  size: vec2f, far: f32, reach: f32, time: f32, most: f32, hit: f32, counted: f32, near_fade: f32, unit: f32, near_clear: f32, lit: f32, seen: u32, half_w: u32, s1: u32, s2: u32,
}
struct Landing { t: f32, facing: u32, passing: u32, level: u32 }   // level: 0 is a miss, else the repeat's level + 1. Above its low 8 bits: the view it was followed for
struct Around { orbit: vec4f, shade: vec2f, edge: vec2f }          // orbit.w is how open the corner is, edge.x how much is left at a soft cut, edge.y the lights it was made for
@group(1) @binding(0) var<uniform> view: View;
struct List { count: u32, at: array<u32> }
@group(1) @binding(6) var<storage, read> list: List;
@group(1) @binding(7) var<uniform> part: vec4u;   // x: 2 for every second pixel, 1 for every one, 0 for those on the list
const NONE = vec2u(0xffffffffu);
/// Which pixel this is the work for, or NONE.
fn pixel_of(id: vec3u, group: vec3u, k: u32) -> vec2u {
  var at = id.xy * part.x;
  if (part.x == 0) { let n = (group.y * 256 + group.x) * 64 + k; if (n >= list.count) { return NONE; } let p = list.at[n]; at = vec2u(p & 0xffffu, p >> 16u); }
  return select(NONE, at, all(at < vec2u(view.size)));
}
struct Aim { rd: vec3f, spread: f32, pixel: f32 }
// The middle ray of a block of pixels, and how far from it the block's other rays are.
fn aimed(id: vec2u, block: f32) -> Aim {
  let a = vec2f(id) * block; let b = min(a + block, view.size); let p = view.window.xy + a / view.size * view.window.zw; let q = view.window.xy + b / view.size * view.window.zw;
  let m = 0.5 * (p + q); let s = abs(q - p); return Aim(normalize(view.forward.xyz + m.x * view.right.xyz + m.y * view.up.xyz), 0.5001 * length(s), min(s.x, s.y));
}
// A direction in 32 bits: the octahedron, unfolded.
fn folded(n: vec3f) -> u32 { let p = n.xy / (abs(n.x) + abs(n.y) + abs(n.z)); return pack2x16snorm(select((1 - abs(p.yx)) * select(vec2f(-1), vec2f(1), p >= vec2f(0)), p, n.z >= 0)); }
fn unfolded(x: u32) -> vec3f { let p = unpack2x16snorm(x); let z = 1 - abs(p.x) - abs(p.y); let t = max(-z, 0.0); return normalize(vec3f(p - t * select(vec2f(-1), vec2f(1), p >= vec2f(0)), z)); }
`;
export const VIEW_BYTES = 9 * 16 + 16 * 4;

/// A formula notes the pass that brought its orbit nearest, and colours by that pass's number. Where two passes come equally
/// near, rounding picked one or the other from pixel to pixel: grain on plain surfaces. A later pass now has to be clearly nearer.
const TIES = /(\b\w+)\s*<\s*trap\s*\)/g;
const steady = (formula) => formula && { ...formula, source: formula.source.replace(TIES, '$1 < trap * 0.9999f)') };

/// What the scene asks the march to count, whether it has shadows, and the like: all that changes the text of a stage.
function needs(scene) {
  const { palette: v, surface, atmospheres } = scene, gathers = [0, 1, 3, 5].includes(v.mapping);
  return {
    passes: gathers || surface?.file.readsOrbit ? Math.max(v.passes, 1) : 0, passing: atmospheres.some((a) => a.file.readsPassing),
    corners: v.corners > 0 && (!surface || surface.file.readsOpenness), shadows: scene.castsShadows !== false && (!surface || surface.file.readsShadows), levels: scene.repeat ? scene.repeat.frames.length : 1,
  };
}

/// The scene's shape: GLSL with functions to call, and the WGSL stages that call them.
export function shapeOf(scene) {
  const { steps, tears, clearing, bounds } = scene, { passes, passing, corners, shadows, levels } = needs(scene);
  // A number that a formula counts with is written into the text, like its Iterations: how often a loop turns has to be known when it is compiled.
  const open = live('knob'), written = () => distanceOf({ ...scene, formula: steady(scene.formula), gathersPasses: passes, live: open }), first = written(), counts = [first.march.entry('marchAll'), first.march.entry('orbitAt'), ...first.glsl.matchAll(/\bint\([^()]*?(knob[a-d]\.[xyzw])/g)].map((m) => m[1]);
  for (const [k, name] of [...open]) if (counts.includes(name)) open.delete(k);
  const distance = written(), { march } = distance, call = (name) => march.entry(name);
  // A function is written out when it is first asked for, so all are asked for before the text is taken.
  const all = call('marchAll'), edge = call('edgeAt'), orbit = call('orbitAt'), [jump, faces, fewer] = steps ? ['nextJump', 'facing', 'fewerPasses'].map(call) : [];
  const glsl = `#version 300 es
${loose('knob')}layout(location = 0) out vec4 unused;
${distance.glsl}
vec3 sceneAt(vec3 p, vec4 viewer, vec4 clearing, float reach) { int level; float tear; float e = ${all}(p, m_Frame(viewer, clearing, reach), level, tear); return vec3(e, tear, float(level)); }
vec3 orbitOf(vec3 p) { return ${orbit}(p); }
float edgeOf(vec3 p, float radius, float shape) { return ${edge}(p, radius, shape); }
${steps ? `float jumpOf(vec3 p, vec3 d) { return ${jump}(p, d); }
vec3 facingOf(vec3 p, float t) { return ${faces}(p, t); }
float fewerOf(vec3 p, vec4 viewer, vec4 clearing, float reach) { return ${fewer}(p, m_Frame(viewer, clearing, reach)); }` : ''}
void main() { unused = vec4(sceneAt(vec3(0), vec4(0), vec4(0), 0.0) + orbitOf(vec3(0)), edgeOf(vec3(0), 1.0, 0.0)); }`;

  const touching = steps ? `${literal(steps.floor)} + ${literal(steps.slope)} * t` : 'view.hit * pixel * t', NEAR = 0.04, PIXELS = 3;
  const wgsl = `${VIEW}
@group(1) @binding(1) var<storage, read_write> landings: array<Landing>;
@group(1) @binding(2) var<storage, read_write> around: array<Around>;
@group(1) @binding(3) var coarse: texture_2d<f32>;
@group(1) @binding(4) var finer: texture_storage_2d<rg32float, write>;
@group(1) @binding(5) var<uniform> block: vec2f;   // this one's width in pixels, and the one's before, or 0
fn at(p: vec3f) -> vec3f { return sceneAt(p, view.viewer, view.clearing, view.reach); }
fn seen(t: f32) -> f32 { return min(exp(view.near_clear - 2.0 * t * view.near_fade), 1.0); }

@compute @workgroup_size(8, 8) fn clear(@builtin(global_invocation_id) id: vec3u) {
  let size = vec2u(ceil(view.size / block.x)); if (any(id.xy >= size)) { return; }
  let begun = select(vec2f(0), textureLoad(coarse, vec2u(vec2f(id.xy) * block.x / max(block.y, 1.0)), 0).xy, block.y > 0); var t = begun.x; var taken = begun.y;
  let look = aimed(id.xy, block.x);
  for (var i = 0; i < 300; i++) {
    if (t >= view.far) { break; }
    let d = at(view.eye.xyz + t * look.rd); let gap = look.spread * t; let e = min(d.x, d.y);
    if (e < ${passing ? `max(3.0 * gap, ${NEAR} * view.unit + gap)` : '3.0 * gap'}) { break; }
    taken += min(e - gap, view.far - t) / e; t += e - gap;
  }
  textureStore(finer, id.xy, vec4f(t, taken, 0, 0));
}

@compute @workgroup_size(8, 8) fn march(@builtin(global_invocation_id) id: vec3u, @builtin(workgroup_id) group: vec3u, @builtin(local_invocation_index) k: u32) {
  let size = vec2u(view.size); let here = pixel_of(id, group, k); if (here.x == NONE.x) { return; } let place = here.y * size.x + here.x;
  if ((landings[place].level >> 8) == view.seen) { return; }   // followed before, for this view
  let look = aimed(here, 1); let rd = look.rd; let pixel = look.pixel; let most = i32(${steps ? steps.count : 'view.most'});
  let begun = ${steps ? 'vec2f(0)' : 'textureLoad(coarse, here / 4, 0).xy'}; var t = ${steps ? literal(steps.start) : 'begun.x'}; var level = 0u;
  var count = 0.0; var before = 0.0; var last = 0.0; var over = 1.0; var taken = begun.y; var part = 0.0;
  for (var i = 0; i < 4096; i++) {
    if (i >= most || t >= view.far) { break; }
    let d = at(view.eye.xyz + t * rd); let e = d.x; let touching = ${touching};
    if (e < touching) {${passing ? ' let spare = (touching - e) / (over + touching - e); before -= last * spare; taken -= part * spare;' : ''} level = u32(d.z) + 1; break; }
${passing ? `    let near = 0.0008 * t; let touch = max(near + 0.0005 * view.unit, ${PIXELS}.0 * pixel * t); let counted = max(${NEAR} - e / view.unit, 0.0) * seen(t);
    last = counted * clamp(1.5 * e / max(near, 1e-9) - 1.0, 0.0, 1.0); over = e - touching;
    count += counted * min(e / touch, 1.0); before += last; part = min(e / touch, 1.0); taken += part * min((view.far - t) / e, 1.0);` : ''}
${steps ? '    let jump = jumpOf(view.eye.xyz + t * rd, rd); if (e >= jump) { t += jump; t += 2e-6 * max(t, length(view.eye.xyz)); } else { t += e; }' : `    t += ${tears ? 'min(e, d.y + 0.25 * pixel * t + 1e-5)' : 'e'};`}
  }
  landings[place] = Landing(t, 0, pack2x16float(vec2f(0.25 * select(count, before, level > 0), min(taken / view.counted, 1.0))), (view.seen << 8) | level);
}

fn slope(p: vec3f, e: f32) -> vec3f {
  let k = vec2f(1, -1); var g = k.xyy * at(p + k.xyy * e).x + k.yyx * at(p + k.yyx * e).x + k.yxy * at(p + k.yxy * e).x + k.xxx * at(p + k.xxx * e).x;
${clearing ? `  // The wall of the cleared room has hardly any slope of its own where its soft edge begins. What is missing comes from the wall, which faces the viewer.
  if (view.clearing.w > 0.001) {
    let v = p - view.viewer.xyz; let fade = view.clearing.z; let r = view.clearing.x; let s = view.clearing.y; let wall = edgeOf(v, r, s); let on = clamp((fade - wall) / max(0.2 * fade, 4.0 * e), 0.0, 1.0); g /= 4.0 * e;
    if (on > 0) { g -= on * (1.0 - clamp(length(g), 0.0, 1.0)) * normalize(vec3f(edgeOf(v + vec3f(e, 0, 0), r, s), edgeOf(v + vec3f(0, e, 0), r, s), edgeOf(v + vec3f(0, 0, e), r, s)) - wall + 1e-12); }
  }` : ''}
  return normalize(g);
}
${shadows ? `// How near the way to a light comes to anything, from three distances along it. Never quite black.
fn shade_to(p: vec3f, way: vec3f, n: vec3f) -> f32 {
  if (dot(way, n) <= 0) { return 1; }
  var t = 0.08; var last = 1e9; var s = 1.0;
  for (var k = 0; k < 3; k++) {
    if (t > 4 || s <= 0.2) { break; }
    let h = ${steps ? 'fewerOf(p + t * view.unit * way, view.viewer, view.clearing, view.reach)' : 'at(p + t * view.unit * way).x'} / view.unit; s = min(s, 10 * h / t); t += max(select(h, 1.5 * h, h >= 0.8 * last), 0.15); last = h;
  }
  return max(clamp(s, 0.0, 1.0), 0.2);
}` : ''}
@compute @workgroup_size(8, 8) fn nearby(@builtin(global_invocation_id) id: vec3u, @builtin(workgroup_id) group: vec3u, @builtin(local_invocation_index) k: u32) {
  let size = vec2u(view.size); let here = pixel_of(id, group, k); if (here.x == NONE.x) { return; } let place = here.y * size.x + here.x;
  let landed = landings[place]; let level = landed.level & 255; if (level == 0 || around[place].edge.y == view.lit) { return; }
  let look = aimed(here, 1); let t = landed.t; let p = view.eye.xyz + t * look.rd; var n: vec3f;
${steps ? `  // Not at the wall of the cleared room, which the formula knows nothing of.
  if (${clearing ? 'view.clearing.w < 0.001 || edgeOf(p - view.viewer.xyz, view.clearing.x, view.clearing.y) > view.clearing.z + 0.15' : 'true'}) { n = facingOf(p, t); } else { n = slope(p, 0.5 * look.pixel * t); }` : '  n = slope(p, 0.5 * look.pixel * t);'}
  var orbit = vec4f(orbitOf(p), 1);${levels > 1 ? ` orbit.y = (f32(level) - 0.5) / ${literal(levels)};` : ''}
${corners ? '  var open = 1.0; var share = 1.0; for (var k = 0; k < 5; k++) { let h = (0.01 + 0.02 * f32(k * k)) * view.unit; open -= (h - at(p + h * n).x) / view.unit * share; share *= 0.7; } orbit.w = clamp(open, 0.0, 1.0);' : ''}
  landings[place].facing = folded(n);
  around[place] = Around(orbit, ${shadows ? 'vec2f(shade_to(p, view.sun.xyz, n), shade_to(p, normalize(view.spot.xyz - p), n))' : 'vec2f(1)'}, vec2f(${bounds?.fade > 0 ? `1 - smoothstep(${literal(-bounds.fade)}, 0.0, edgeOf(p - vec3f(${bounds.centre.map(literal).join(', ')}), ${literal(bounds.radius)}, ${literal(bounds.shape)}))` : '1'}, view.lit));
}`;
  return { glsl, wgsl, clears: !steps };
}

/// The scene's look: its colours, its surface effect, its atmospheres and the app's grading.
export function lookOf(scene) {
  const { surface, atmospheres, bounds, palette: v } = scene, { passing } = needs(scene), support = distanceOf(scene).support;
  const effect = (name, prefix, metal, entry) => { const t = new Translation({ prefix, outer: support, live: live(name) }).add(metal); const called = t.entry(entry); return { entry: called, glsl: t.glsl }; };
  const skin = surface && effect('skin', 'l_', surfaceMetal(surface, scene), 'surfaceAt'), air = atmospheres.map((a, k) => ({ ...effect(`air${'abcdefgh'[k]}`, `a${k}_`, airMetal(a.file, scene.rows), 'airAt'), name: `airOf${'ABCDEFGH'[k]}`, late: a.file.followsGrade }));
  const AIR = 'vec3 color, vec3 eye, vec3 rd, bool hit, float distance, vec2 passing, float time', SKIN = 'vec3 own, vec3 p, vec3 facing, vec3 rd, vec4 orbit, vec2 shade, float time, vec3 right, vec3 up, vec3 forward';
  const names = (list) => list.replace(/\b(vec\d|float|bool) /g, '');
  const glsl = `#version 300 es
${surface ? loose('skin') : ''}${atmospheres.map((_, k) => loose(`air${'abcdefgh'[k]}`)).join('')}layout(location = 0) out vec4 unused;
${[SUPPORT, support.glsl, skin?.glsl ?? '', ...air.map((a) => a.glsl)].join('\n')}
${skin ? `vec3 surfaceOf(${SKIN}) { return ${skin.entry}(${names(SKIN)}); }` : ''}
${air.map((a) => `vec3 ${a.name}(${AIR}) { return ${a.entry}(${names(AIR)}); }`).join('\n')}
void main() { unused = vec4(0); }`;
  const through = (late) => air.filter((a) => a.late === late).map((a) => `  c = ${a.name}(c, view.eye.xyz, rd, hit, t / view.unit, passing, view.time);\n`).join('');
  const wgsl = `${VIEW}
@group(1) @binding(1) var<storage, read> landings: array<Landing>;
@group(1) @binding(2) var<storage, read> around: array<Around>;
@group(1) @binding(3) var drawn: texture_storage_2d<rgba16float, write>;
struct Look {
  stops: array<vec4f, 8>, bloom: vec4f, hue: vec2f, lean: vec2f, span: vec2f, count: f32, mapping: f32, loops: f32, smoothing: f32, blend: f32, repeats: f32, turned: f32, corners: f32,
  sun_strength: f32, spot_strength: f32, warmth: f32, shininess: f32, hue_amount: f32, saturation: f32, contrast: f32, bloom_strength: f32, bloom_passing: f32, highlights: f32, vibrance: f32,
  shadows: f32, curve: f32, vignette: f32, tonemap: f32, gamma: f32,
}
@group(1) @binding(4) var<uniform> v: Look;
fn gradient_at(x: f32) -> vec3f {
  let t = clamp(x, 0.0, 1.0); let count = i32(v.count); let first = v.stops[0]; let last = v.stops[count - 1]; var a = last; var b = last; var part = 0.0;
  if (count == 1) { return first.rgb; }
  if (t < first.w || t >= last.w) {
    if (v.loops == 0) { return select(last.rgb, first.rgb, t < first.w); }
    b = first; let gap = 1 - last.w + first.w; if (gap > 0) { part = select(t + 1 - last.w, t - last.w, t >= last.w) / gap; }
  } else { for (var i = 0; i < 7; i++) { if (i >= count - 1) { break; } let p = v.stops[i]; let q = v.stops[i + 1]; if (t >= p.w && t <= q.w) { a = p; b = q; let gap = q.w - p.w; if (gap > 0) { part = (t - p.w) / gap; } break; } } }
  return mix(a.rgb, b.rgb, mix(part, part * part * (3 - 2 * part), v.smoothing));
}
fn light_of(c: vec3f) -> f32 { return dot(c, vec3f(0.299, 0.587, 0.114)); }
@compute @workgroup_size(8, 8) fn look(@builtin(global_invocation_id) id: vec3u, @builtin(workgroup_id) group: vec3u, @builtin(local_invocation_index) k: u32) {
  let size = vec2u(view.size); let here = pixel_of(id, group, k); if (here.x == NONE.x) { return; } let place = here.y * size.x + here.x;
  let landed = landings[place]; let hit = (landed.level & 255) > 0; let t = landed.t; let rd = aimed(here, 1).rd; let passing = unpack2x16float(landed.passing); var c = vec3f(0);
  if (hit) {
    let near = around[place]; let orbit = near.orbit; let shade = near.shade; let n = unfolded(landed.facing); let p = view.eye.xyz + t * rd;
    var where_to = orbit.x;
    switch i32(v.mapping) { case 1: { where_to = orbit.y; } case 2: { where_to = clamp(t / view.unit * 0.1, 0.0, 1.0); } case 3: { where_to = orbit.z; } case 4: { where_to = clamp(n.y * 0.5 + 0.5, 0.0, 1.0); } case 5: { where_to = mix(orbit.x, orbit.y, clamp(v.blend, 0.0, 1.0)); } default: {} }
    let own = gradient_at(fract(where_to * v.repeats + v.turned));
${surface ? '    c = surfaceOf(own, p, n, rd, orbit, shade, view.time, view.right.xyz, view.up.xyz, view.forward.xyz);' : `    let sun = view.sun.xyz; let warm = vec3f(1 + 0.25 * v.warmth, 1, 1 - 0.45 * v.warmth); let to = (view.spot.xyz - p) / view.unit; let away = max(length(to), 1e-6); let spot = to / away;
    let bright = max(dot(spot, n), 0.0) * pow(away, -2.25) * v.spot_strength * shade.y; let sunny = max(dot(view.sun.w * sun, n), 0.0) * v.sun_strength * shade.x;
    let ambient = (0.15 + 0.1 * (n.y * 0.5 + 0.5)) * mix(1.0, orbit.w, v.corners); c = own * (bright * warm + sunny + ambient);
    let edge = max(1 - clamp(-dot(n, rd), 0.0, 1.0), 0.0); let glance = 0.04 + 0.96 * edge * edge * edge * edge * edge;
    c += 2 * glance * (pow(max(dot(n, normalize(spot - rd)), 1e-6), v.shininess) * bright * warm + pow(max(dot(n, normalize(view.sun.w * sun - rd)), 1e-6), v.shininess) * sunny);`}
  }
${through(false)}  c = clamp(c, vec3f(0), vec3f(8));
  if (v.hue_amount > 0) {   // around the colour wheel
    let y = vec3f(light_of(c), dot(c, vec3f(0.596, -0.274, -0.322)), dot(c, vec3f(0.211, -0.523, 0.312))); let i = y.y * v.hue.x - y.z * v.hue.y; let q = y.y * v.hue.y + y.z * v.hue.x;
    c = mix(c, clamp(vec3f(y.x + 0.956 * i + 0.621 * q, y.x - 0.272 * i - 0.647 * q, y.x - 1.106 * i + 1.703 * q), vec3f(0), vec3f(1)), v.hue_amount);
  }
  c = mix(vec3f(dot(c, vec3f(0.2126, 0.7152, 0.0722))), c, v.saturation);
  c = (c - 0.5) * v.contrast + 0.5;
${through(true)}
  if (v.bloom_strength > 1e-3) {
    let begins = 0.52 - 0.3 * v.bloom_strength; var amount = smoothstep(begins - 0.18, begins + 0.18, light_of(c)) * (0.18 + 1.25 * v.bloom_strength);
${passing ? '    if (hit) { amount += smoothstep(0.04, 0.35, clamp(passing.x * v.bloom_passing, 0.0, 1.0)) * (0.25 + 0.95 * v.bloom_strength); }' : ''}
    c += mix(v.bloom.rgb, clamp(c + 0.08, vec3f(0), vec3f(1)), 0.35) * amount;
  }
  c *= 1 + v.highlights; c = mix(vec3f(light_of(c)), c, 1 + (1 - max(c.r, max(c.g, c.b))) * v.vibrance); c += v.shadows * (1 - c);
  if (abs(v.curve) > 1e-3) { let d = c - 0.5; c = sign(d) * 0.5 * pow(abs(d) * 2, vec3f(1 / (1 + 0.7 * v.curve))) + 0.5; }
  if (v.vignette > 1e-3) { let a = clamp(0.5 + 0.5 * (vec2f(dot(rd, view.right.xyz), dot(rd, view.up.xyz)) / max(dot(rd, view.forward.xyz), 1e-6) - v.lean) / v.span, vec2f(0), vec2f(1)); let q = a * (1 - a); c *= mix(1.0, 0.5 + 0.5 * pow(max(16 * q.x * q.y, 1e-4), 0.2), v.vignette); }
  c = max(c, vec3f(0)); c = mix(min(c, vec3f(1)), clamp(c * (2.51 * c + 0.03) / (c * (2.43 * c + 0.59) + 0.14), vec3f(0), vec3f(1)), v.tonemap); c = clamp(pow(max(c, vec3f(1e-4)), vec3f(v.gamma)), vec3f(0), vec3f(1));
${bounds?.fade > 0 ? '  if (hit) { c *= around[place].edge.x; }' : ''}
  textureStore(drawn, here / max(part.x, 1), vec4f(c, select(0.0, t, hit)));
}`;
  return { glsl, wgsl, filter: filterFor(scene) };
}
