// Writes the GLSL that draws one scene. The shape, the march, the look and their numbers follow the
// verified engine (Compiler.swift, ShaderLibrary.swift and Atmosphere.swift in Threshold-engine).
// Names there are kept here, so the two can be read side by side.
//
// Everything about a scene is written into its shader as numbers, as in the engine's locked scenes. Only
// the view and the time are uniforms.
import { EFFECT_INPUTS, FORMULA_SUPPORT, SHARED, TRANSFORMS } from './engine-metal.js?v=';
import { withHelpers } from './effect-file.js?v=';
import { SUPPORT, Translation, literal } from './metal.js?v=';
import { length, looksAcross, packed, scaled, turned, usesStart } from './scene-file.js?v=';

/// Numbers, as Metal and as GLSL.
const n = (x) => literal(x).replace(/[()]/g, '') + 'f', float3 = (v) => `float3(${v.map(n).join(', ')})`;
const vec = (v) => `vec${v.length}(${v.map(literal).join(', ')})`;

// ── The formula ──
const PARAMETERS = 'FormulaParams fp; fp.rotMatrix1 = float3x3(1.0f); fp.rotMatrix2 = float3x3(1.0f); fp.rotationFlags = 0u;';
function formulaMetal(file, iterations) {
  const { entry } = file, fewer = Math.max(Math.trunc(iterations * 2 / 5), 3);
  return `${file.source}
    static float formulaDistance(float3 p, constant float* v) { ${PARAMETERS} return ${entry}_Dist(p, fp, fp.rotMatrix1, ${iterations}); }
    ${file.gathers ? `static float3 formulaOrbit(float3 p, int passes) {
      ${PARAMETERS} OrbitData o; o.trap = 1.0f; o.trapIteration = 0; o.trapPosition = o.finalP = float3(0); o.iterationsUsed = ${iterations}; o.derivativeW = 1.0f; o.jacobian = float3x3(1.0f); o.hasJacobian = false;
      ${entry}(p, fp, fp.rotMatrix1, ${iterations}, passes, o);
      return float3(sqrt(saturate(o.trap)), float(o.trapIteration) / float(max(o.iterationsUsed, 1)), atan2(o.trapPosition.y, o.trapPosition.x) * 0.15915494f + 0.5f);
    }` : ''}
    ${file.tears ? `// Its (logarithm of the scale, phase) say where the edges are, all of them balls around the middle.
    static float formulaEdge(float3 p) {
      ${PARAMETERS} const float2 rings = THRESHOLD_CUSTOM_RADIAL_REPEAT; if (rings.x <= 0) return 1e9f;
      const float r = length(p), o = floor(log(max(r, 1e-10f)) / rings.x - rings.y) + rings.y;
      return max(min(r - exp(o * rings.x), exp((o + 1.0f) * rings.x) - r), 0.0f);
    }
    static float formulaCrossing(float3 p, float3 d) {
      ${PARAMETERS} const float2 rings = THRESHOLD_CUSTOM_RADIAL_REPEAT; if (rings.x <= 0) return 1e9f;
      const float r = length(p), o = floor(log(max(r, 1e-10f)) / rings.x - rings.y) + rings.y, inner = exp(o * rings.x), outer = exp((o + 1.0f) * rings.x);
      const float b = dot(p, d); const float3 side = cross(p, d); const float past = dot(side, side), within = inner * inner - past;
      const bool enters = b < 0 && within > 0; const float root = sqrt(max(enters ? within : outer * outer - past, 0.0f));
      return max((enters ? -root : root) - b, 0.0f);
    }` : ''}
    ${file.faces ? `static float formulaFewer(float3 p, constant float* v) { ${PARAMETERS} return ${entry}_Dist(p, fp, fp.rotMatrix1, ${fewer}); }
    static float3 formulaFacing(float3 p, float t) {
      ${PARAMETERS} const float3 q = abs(p); const float e = max(0.0005f * t, max(0.0001f, 2.4e-7f * max(q.x, max(q.y, q.z))));
      return THRESHOLD_CUSTOM_NORMAL_GRADIENT(p, fp, ${fewer}, e, ${entry}_Dist(p, fp, fp.rotMatrix1, ${iterations}));
    }` : ''}`;
}

// ── Solids repeated on the corners, edges and faces of solids ──
function repeatMetal({ frames, upright }) {
  let text = `
    static float3 foldCube(float3 q) { const float3 a = abs(q); const float low = min(a.x, a.y), high = max(a.x, a.y); return float3(max(high, a.z), max(low, min(high, a.z)), min(low, a.z)); }
    static float3 foldTetrahedron(float3 q) { const float3 a = foldCube(q); const bool odd = ((q.x < 0) != (q.y < 0)) != (q.z < 0); return float3(a.x, a.y, odd ? -a.z : a.z); }
    static float3 foldIcosahedron(float3 q) {
      const float3 n = ${float3(upright.wall)}; float3 a = abs(q);
      for (int round = 0; round < 3; ++round) a = abs(a - 2.0f * min(dot(a, n), 0.0f) * n);
      return float3(${upright.back.map((r) => `dot(a, ${float3(r)})`).join(', ')});
    }
    static float repeatDistance(float3 q, thread int& level) {
      float best = 1e9f, x; level = 0;\n`, size = 1;
  frames.forEach(({ group, face, drawn, link }, k) => {
    text += `      q = fold${group[0].toUpperCase()}${group.slice(1)}(q);\n`;
    if (drawn) {
      const box = face && group === 'cube' && face.normal[0] > 0.9999;
      text += box ? `      { const float3 b = max(q - ${n(face.height * size)}, 0.0f); x = length(b) + min(q.x - ${n(face.height * size)}, 0.0f); }\n` : face ? `      x = dot(q, ${float3(face.normal)}) - ${n(face.height * size)};\n` : `      x = length(q) - ${n(size)};\n`;
      text += `      if (x < best) { best = x; level = ${k}; }\n`;
    }
    if (link) { text += `      q -= ${float3(scaled(link.site, size))};\n`; size *= link.ratio; }
  });
  return `${text}      return best;\n    }\n`;
}

// ── The distance to the scene ──
function marchMetal(scene) {
  const { formula, repeat, clearing, bounds, tears, steps } = scene, numbers = [...scene.rows.flat(), scene.size, scene.container, 1];
  const shape = repeat ? 'repeatDistance(m.p, level)' : 'formulaDistance(m.p, kNumbers)', edge = formula?.tears ? 'tearAt(m, formulaEdge(m.p)); ' : '';
  let maps = '', rest = null, all = '';
  for (const t of scene.transforms) {
    const [name, words] = packed(t), at = numbers.length; numbers.push(...words);
    // The first tear is looked across. Any after it only stop the step.
    const isFirst = looksAcross(t) && rest === null, call = (own, last) => `m = ${own}(m, kNumbers + ${at}${last}); `, own = call(isFirst ? name.replace('<false>', '') : name, isFirst ? ', x' : usesStart(t) ? ', from' : '');
    all += call(name, usesStart(t) ? ', from' : ''); if (rest !== null) rest += own; else { maps += own; if (isFirst) rest = ''; }
  }
  if (rest !== null) rest += edge; else maps += edge;
  const isPlain = formula && !scene.transforms.length, passes = scene.gathersPasses;
  const step = isPlain ? `FORMULA(formulaDistance, kNumbers, true) ${edge && 'tear = min(tear, formulaEdge(q) * w[12]);'}` : rest !== null ? `TORN(kNumbers, ${maps}, ${rest}, ${shape})` : `WARPED(kNumbers, ${maps}, ${shape})`;
  const text = `
    struct Frame { float4 viewer, clearing; float reach; };
    ${SHARED}
    ${TRANSFORMS}
    ${repeat ? repeatMetal(repeat) : ''}
    static float marchAll(float3 p, constant Frame& f, thread int& level, thread float& tear) {
      const bool clearing = ${!!clearing}; level = 0; tear = 1e9f;
      ${step}
      return ${bounds ? `max(e, solidEdge(p - ${float3(bounds.centre)}, ${n(bounds.radius)}, ${n(bounds.shape)}))` : 'e'};
    }
    static float3 orbitAt(float3 p) {
      ${formula?.gathers && passes ? `constant float* w = kNumbers; Warp m = { placed(float4(p, 1), w), 1.0f, 0.0f, 1e9f, 1e9f }; const float3 from = m.p; (void)from; ${all}return formulaOrbit(m.p, ${passes});` : 'return float3(1, 0.5f, 0.5f);'}
    }
    static float edgeAt(float3 p, float radius, float shape) { return solidEdge(p, radius, shape); }
    ${steps ? `// How far the next jump of the distance is, and the direction the formula says it faces.
    static float nextJump(float3 p, float3 d) { constant float* w = kNumbers; ${formula.tears ? 'const float3 way = placed(float4(d, 0), w); return formulaCrossing(placed(float4(p, 1), w), normalize(way)) * w[12];' : '(void)w; return 1e9f;'} }
    static float3 facing(float3 p, float t) {
      constant float* w = kNumbers; const float3 g = formulaFacing(placed(float4(p, 1), w), t / w[12]);
      return normalize(g.x * float3(w[0], w[1], w[2]) + g.y * float3(w[4], w[5], w[6]) + g.z * float3(w[8], w[9], w[10]));
    }
    static float fewerPasses(float3 p, constant Frame& f) { const bool clearing = ${!!clearing}; FORMULA(formulaFewer, kNumbers, true) return e; }` : ''}`;
  return { text, numbers };
}

// ── What lies on the surface and in the air ──
const inShape = (rows) => `static float3 inShape(float3 v, float w) { const float4 x = float4(v, w); return float3(${rows.map((r) => `dot(float4(${r.map(n).join(', ')}), x)`).join(', ')}); }`;
export function surfaceMetal({ file, usesSceneColors }, scene) {
  const v = scene.palette, to = (p, w) => scene.rows.map((r) => r[0] * p[0] + r[1] * p[1] + r[2] * p[2] + r[3] * w), sun = scaled(to(v.sun, 0), scene.size);
  return `${file.source}
    ${inShape(scene.rows)}
    static float3 surfaceAt(float3 own, float3 p, float3 facing, float3 rd, float4 orbit, float2 shade, float time, float3 right, float3 up, float3 forward) {
      SurfaceInput x; x.position = inShape(p, 1); x.normal = normalize(inShape(facing, 0)); x.viewDirection = -normalize(inShape(rd, 0));
      x.baseColor = own; x.time = time; x.useSceneColors = ${usesSceneColors};
      const float3 spot = ${float3(to(v.spot, 1))}, to = spot - x.position; const float far = max(length(to), 1e-6f);
      x.lighting = { spot, ${n(v.spotStrength)}, ${n(v.spotSize)}, ${n(v.spotWarmth)}, ${n(v.sunLevel)}, ${float3(sun)}, ${n(v.sunStrength)}, ${n(v.shininess)}, float2(0) };
      x.spotDirection = to / far; x.spotAttenuation = far * sqrt(far); x.spotShadow = shade.y; x.sunShadow = shade.x;
      x.sunDirection = ${float3(file.sun ? file.sun : sun)}; x.trap = orbit.x * orbit.x; x.colorMix = ${n(v.mix)}; x.openness = mix(1.0f, orbit.w, ${n(v.corners)});
      x.cameraRight = normalize(inShape(right, 0)); x.cameraUp = normalize(inShape(up, 0)); x.cameraBack = -normalize(inShape(forward, 0));
      ${PARAMETERS} return max(${file.entry}(x, fp), 0.0f);
    }`;
}
export const airMetal = (file, rows) => `${file.source}
    ${inShape(rows)}
    static float3 airAt(float3 color, float3 eye, float3 rd, bool hit, float distance, float2 passing, float time) {
      AtmosphereInput x; x.color = color; x.rayOrigin = inShape(eye, 1); x.rayDirection = normalize(inShape(rd, 0)); x.hit = hit; x.distance = hit ? distance : 1000.0f; x.time = time; x.glow = passing.x; x.steps = passing.y;
      ${PARAMETERS} return ${file.followsGrade ? '' : 'max('}${file.entry}(x, fp)${file.followsGrade ? '' : ', 0.0f)'};
    }`;

const SEEN = `
uniform vec3 eye, right, up, forward; uniform vec4 window; uniform vec2 size, span, lean; uniform float far, time, turned; uniform vec2 hue; uniform int most;
uniform vec4 viewer, clearing; uniform float reach; uniform vec3 held0, held1;
`;
// The middle ray of a block of pixels, and how far from it the block's other rays are. (Aim)
const AIM = `
struct Aim { vec3 rd; float spread, pixel; };
Aim aim(ivec2 id, int block) {
  vec2 a = vec2(id * block), b = min(a + float(block), size), p = window.xy + a / size * window.zw, q = window.xy + b / size * window.zw, m = 0.5 * (p + q), s = abs(q - p);
  return Aim(normalize(forward + m.x * right + m.y * up), 0.5001 * length(s), min(s.x, s.y));
}
`;
const HEAD = '#version 300 es\nprecision highp float; precision highp int; precision highp sampler2D;\n';

/// The app's filters over the finished picture, or null. Row 0 is at the bottom here, and at the top in the app.
export function filterFor({ kernel, outline }) {
  if (!kernel && !outline) return null;
  const places = kernel?.places ?? 0;
  return HEAD + `
uniform sampler2D picture; uniform vec2 size, whole; layout(location = 0) out vec4 shown;
vec3 at(ivec2 id, int x, int y) { return texelFetch(picture, clamp(id + ivec2(x, -y), ivec2(0), ivec2(size) - 1), 0).rgb; }
float light(vec2 p) { return dot(texture(picture, clamp(p, vec2(0.5), size - 0.5) / whole).rgb, vec3(0.2126, 0.7152, 0.0722)); }
${outline ? `float edge(vec2 p) {
  const float r = ${literal(outline.radius)}, s = ${literal(outline.smoothing)};
  vec2 change = vec2(light(p + vec2(r, -s)) + light(p + vec2(r, s)) - light(p - vec2(r, -s)) - light(p - vec2(r, s)), light(p + vec2(-s, r)) + light(p + vec2(s, r)) - light(p - vec2(-s, r)) - light(p - vec2(s, r)));
  return smoothstep(${literal(outline.threshold)}, ${literal(outline.end)}, 0.25 * length(change));
}` : ''}
void main() {
  ivec2 id = ivec2(gl_FragCoord.xy); vec3 c = at(id, 0, 0);
${kernel ? `  { vec3 x${Array.from({ length: places }, (_, j) => `, r${j} = vec3(0)`).join('')};
${kernel.taps.map(([x, y, ...w]) => `    x = at(id, ${x}, ${y});${w.map((v, j) => ` r${j} += x * ${literal(v)};`).join('')}\n`).join('')}
    c = mix(c, (${Array.from({ length: places }, (_, j) => `max(r${j}, 0.0)`).join(' + ')}) * ${literal(1 / places)}, ${literal(kernel.strength)}); }` : ''}
${outline ? `  vec2 p = gl_FragCoord.xy; float mask = edge(p);
  mask = mix(mask, 0.25 * (edge(p + vec2(0.25, 0.25)) + edge(p + vec2(-0.25, 0.25)) + edge(p + vec2(0.25, -0.25)) + edge(p + vec2(-0.25, -0.25))), ${literal(outline.antiAliasing)});
  c *= 1.0 - mask * ${literal(outline.strength)};` : ''}
  shown = vec4(c, 1);
}`;
}

/// How far a place is from a scene, as GLSL. `scene.live` may say which of the formula's numbers are read while drawing: a Map from index to the GLSL that reads it.
/// - Returns: { text, numbers, formula, march, support }, translations to be written one after another, and `glsl`, which does so.
export function distanceOf(scene) {
  const support = new Translation({ prefix: 's_' }).add(FORMULA_SUPPORT + '\n' + EFFECT_INPUTS), { text, numbers } = marchMetal(scene);
  const formula = scene.formula && new Translation({ prefix: 'f_', parameters: scene.parameters, live: scene.live, outer: support, numbers }).add(formulaMetal({ ...scene.formula, source: withHelpers(scene.formula, scene.helpers) }, scene.iterations));
  const march = new Translation({ prefix: 'm_', numbers, outer: formula ?? support, globals: { kNumbers: 'numbers' } }).add(text);
  return { support, formula, march, get glsl() { return [SUPPORT, support.glsl, formula?.glsl ?? '', march.glsl].join('\n'); } };
}

/// The shaders of a scene: `blocks`, which clears the way for a block of pixels at once, and `picture`, and the
/// app's filters over that, `filter`.
/// `sampled` is `picture` for some of the pixels.
/// `blocks` is null for a scene whose rays have to be followed one by one.
export function shadersFor(scene) {
  const { palette: v, surface, atmospheres, bounds, clearing, steps, repeat } = scene, unit = literal(scene.size), inverse = literal(1 / scene.size);
  const gathers = [0, 1, 3, 5].includes(v.mapping); scene = { ...scene, gathersPasses: gathers || surface?.file.readsOrbit ? Math.max(v.passes, 1) : 0 };
  // The numbers a hand can move in a headset are read each frame. The others are written into the shader.
  const live = scene.live ?? new Map((scene.held ?? []).slice(0, 2).flatMap((h, k) => h.indices.map((index, j) => [index, `held${k}.${'xyz'[j]}`])));
  const distance = distanceOf({ ...scene, live }), { support, march } = distance;
  const marchAll = march.entry('marchAll'), Frame = 'm_Frame';
  const VIEW = SEEN + (scene.live ? 'uniform float knob[16];\n' : ''), written = () => distance.glsl;
  // An atmosphere may ask how close a ray passed to surfaces, or how many steps it took. The march then keeps count.
  const passing = atmospheres.some((a) => a.file.readsPassing), counts = `
const float kNear = 0.04, kPixels = 3.0, kUnit = ${unit};
float seen(float t) { return min(exp(${literal(scene.nearnessClear)} - 2.0 * t * ${literal(scene.nearnessFade)}), 1.0); }`;
  const FRAME = `${Frame} frameNow() { return ${Frame}(viewer, clearing, reach); }`;

  const blocks = steps ? null : HEAD + VIEW + AIM + written() + `
${passing ? counts : ''}
uniform sampler2D parent; uniform int block, coarser; layout(location = 0) out vec2 cleared;
${FRAME}
void main() {
  ivec2 id = ivec2(gl_FragCoord.xy); vec2 begun = coarser > 0 ? texelFetch(parent, id * block / coarser, 0).xy : vec2(0); float t = begun.x, taken = begun.y;
  Aim look = aim(id, block); ${Frame} f = frameNow(); int level; float tear;
  for (int i = 0; i < 300 && t < far; ++i) {
    float e = ${marchAll}(eye + t * look.rd, f, level, tear), gap = look.spread * t; e = min(e, tear);
    if (e < ${passing ? 'max(3.0 * gap, kNear * kUnit + gap)' : '3.0 * gap'}) break;
    taken += min(e - gap, far - t) / e; t += e - gap;
  }
  cleared = vec2(t, taken);
}`;

  const orbitAt = march.entry('orbitAt'), edgeAt = march.entry('edgeAt'), extra = steps && { nextJump: march.entry('nextJump'), facing: march.entry('facing'), fewer: march.entry('fewerPasses') };
  const corners = v.corners > 0 && (!surface || surface.file.readsOpenness), shadows = scene.castsShadows !== false && (!surface || surface.file.readsShadows), levels = repeat ? repeat.frames.length : 1;
  const light = surface?.file.sun ? turned(scene.rotation, surface.file.sun) : v.sun, towards = scaled(light, 1 / (length(light) || 1));
  const effect = (prefix, values, metal, entry) => { const t = new Translation({ prefix, outer: support, parameters: values }).add(metal); return [t.entry(entry), t]; };
  const [surfaceAt, surfaceText] = surface ? effect('l_', surface.values, surfaceMetal(surface, scene), 'surfaceAt') : [];
  const air = atmospheres.map((a, k) => { const [name, t] = effect(`a${k}_`, a.values, airMetal(a.file, scene.rows), 'airAt'); return { name, glsl: t.glsl, late: a.file.followsGrade }; });
  const through = (late) => air.filter((a) => a.late === late).map((a) => `  c = ${a.name}(c, eye, rd, hit, t * ${inverse}, passing, time);\n`).join('');
  const place = ['orbit.x', 'orbit.y', `clamp(t * ${inverse} * 0.1, 0.0, 1.0)`, 'orbit.z', 'clamp(n.y * 0.5 + 0.5, 0.0, 1.0)', `mix(orbit.x, orbit.y, ${literal(Math.min(Math.max(v.mix, 0), 1))})`][v.mapping] ?? 'orbit.x';
  const warmth = Math.min(Math.max(v.spotWarmth, -1), 1), exact = (e) => `${marchAll}(${e}, f, level, tear)`, touching = steps ? `${literal(steps.floor)} + ${literal(steps.slope)} * t` : `${literal(scene.hitSize)} * pixel * t`;

  // The picture's shader is put together from fragments, one for each thing it does, and holds only what this scene uses.
  // `assemble` fills in the two slots in which the passes differ: which pixel it draws, and what it hands on.
  const space = HEAD + VIEW + AIM + written() + '\n' + (surfaceText?.glsl ?? '') + air.map((a) => a.glsl).join('\n'), helpers = `${FRAME}
${counts}
const vec4 kStops[${v.stops.length}] = vec4[](${v.stops.map(vec).join(', ')});
vec3 gradientAt(float t) {
  const int count = ${v.stops.length}; t = clamp(t, 0.0, 1.0); if (count == 1) return kStops[0].rgb;
  float first = kStops[0].w, last = kStops[count - 1].w, x = 0.0; int a = count - 1, b = count - 1;
  if (t < first || t >= last) {
    ${v.loops ? 'b = 0; float gap = 1.0 - last + first; x = gap > 0.0 ? (t >= last ? t - last : t + 1.0 - last) / gap : 0.0;' : 'return t < first ? kStops[0].rgb : kStops[count - 1].rgb;'}
  } else for (int i = 0; i < count - 1; ++i) if (t >= kStops[i].w && t <= kStops[i + 1].w) { a = i; b = i + 1; float gap = kStops[b].w - kStops[a].w; x = gap > 0.0 ? (t - kStops[a].w) / gap : 0.0; break; }
  return mix(kStops[a].rgb, kStops[b].rgb, mix(x, x * x * (3.0 - 2.0 * x), ${literal(v.smoothing)}));
}
vec3 slope(vec3 p, float e, ${Frame} f) {
  int level; float tear; const vec2 k = vec2(1, -1);
  vec3 g = k.xyy * ${exact('p + k.xyy * e')} + k.yyx * ${exact('p + k.yyx * e')} + k.yxy * ${exact('p + k.yxy * e')} + k.xxx * ${exact('p + k.xxx * e')};
${clearing ? `  // The wall of the cleared room has hardly any slope of its own where its soft edge begins. What is missing comes from the wall, which faces the viewer.
  if (f.clearing.w > 0.001) {
    vec3 v = p - f.viewer.xyz; float fade = f.clearing.z, r = f.clearing.x, shape = f.clearing.y, wall = ${edgeAt}(v, r, shape), on = clamp((fade - wall) / max(0.2 * fade, 4.0 * e), 0.0, 1.0); g /= 4.0 * e;
    if (on > 0.0) g -= on * (1.0 - clamp(length(g), 0.0, 1.0)) * normalize(vec3(${edgeAt}(v + vec3(e, 0, 0), r, shape), ${edgeAt}(v + vec3(0, e, 0), r, shape), ${edgeAt}(v + vec3(0, 0, e), r, shape)) - wall + 1e-12);
  }` : ''}
  return normalize(g);
}
// How near the way to a light comes to anything, from three distances along it. Never quite black.
float shadeTo(vec3 p, vec3 way, vec3 n, ${Frame} f) {
  if (dot(way, n) <= 0.0) return 1.0;
  float t = 0.08, last = 1e9, s = 1.0, tear; int level;
  for (int k = 0; k < 3 && t <= 4.0 && s > 0.2; ++k) { float h = ${steps ? `${extra.fewer}(p + t * kUnit * way, f)` : exact('p + t * kUnit * way')} / kUnit; s = min(s, 10.0 * h / t); t += max(h >= 0.8 * last ? 1.5 * h : h, 0.15); last = h; }
  return max(clamp(s, 0.0, 1.0), 0.2);
}
`, follow = ` Aim look = aim(id, 1); vec3 rd = look.rd; float pixel = look.pixel; ${Frame} f = frameNow();
  vec2 begun = ${steps ? 'vec2(0)' : 'texelFetch(cleared, id / 4, 0).xy'}; float t = begun.x, tear; int level = 0; bool hit = false;
  float count = 0.0, before = 0.0, last = 0.0, over = 1.0, taken = begun.y, part = 0.0;
${steps ? `  t = max(t, ${literal(steps.start)});` : ''}
  for (int i = 0; i < ${steps ? steps.count : 'most'} && t < far; ++i) {
    float e = ${exact('eye + t * rd')}, touching = ${touching};
    if (e < touching) {${passing ? ' float spare = (touching - e) / (over + touching - e); before -= last * spare; taken -= part * spare;' : ''} hit = true; break; }
${passing ? `    float near = 0.0008 * t, touch = max(near + 0.0005 * kUnit, kPixels * pixel * t), counted = max(kNear - e / kUnit, 0.0) * seen(t);
    last = counted * clamp(1.5 * e / max(near, 1e-9) - 1.0, 0.0, 1.0); over = e - touching;
    count += counted * min(e / touch, 1.0); before += last; part = min(e / touch, 1.0); taken += part * min((far - t) / e, 1.0);` : ''}
${steps ? `    float jump = ${extra.nextJump}(eye + t * rd, rd); if (e >= jump) { t += jump; t += 2e-6 * max(t, length(eye)); } else t += e;`
    : `    t += ${scene.tears ? 'min(e, tear + 0.25 * pixel * t + 1e-5)' : 'e'};`}
  }
`, shade = `  vec2 passing = vec2(0.25 * (hit ? before : count), min(taken / ${literal(scene.countedSteps)}, 1.0)); vec3 c = vec3(0);
  if (hit) {
    vec3 p = eye + t * rd, n;
${steps ? `    // Not at the wall of the cleared room, which the formula knows nothing of.
    if (${clearing ? `f.clearing.w < 0.001 || ${edgeAt}(p - f.viewer.xyz, f.clearing.x, f.clearing.y) > f.clearing.z + 0.15` : 'true'}) n = ${extra.facing}(p, t); else` : ''}
    n = slope(p, 0.5 * pixel * t, f);
    vec4 orbit = vec4(${orbitAt}(p), 1);${levels > 1 ? ` orbit.y = (float(level) + 0.5) / ${literal(levels)};` : ''}
${corners ? `    { float open = 1.0, share = 1.0; for (int k = 0; k < 5; ++k) { float h = (0.01 + 0.02 * float(k * k)) * kUnit; int other; open -= (h - ${marchAll}(p + h * n, f, other, tear)) / kUnit * share; share *= 0.7; } orbit.w = clamp(open, 0.0, 1.0); }` : ''}
    vec2 shade = ${shadows ? `vec2(shadeTo(p, ${vec(towards)}, n, f), shadeTo(p, normalize(${vec(v.spot)} - p), n, f))` : 'vec2(1)'};
    vec3 own = gradientAt(fract((${place}) * ${literal(v.repeats)} + turned));
${surface ? `    c = ${surfaceAt}(own, p, n, rd, orbit, shade, time, right, up, forward);` : `    const vec3 sun = ${vec(v.sun)}, warm = ${vec([1 + 0.25 * warmth, 1, 1 - 0.45 * warmth])};
    vec3 to = (${vec(v.spot)} - p) * ${inverse}; float away = max(length(to), 1e-6); vec3 spot = to / away;
    float bright = max(dot(spot, n), 0.0) * pow(away, -2.25) * ${literal(0.25 * v.spotStrength)} * shade.y, sunny = max(dot(sun, n), 0.0) * ${literal(v.sunStrength)} * shade.x;
    float ambient = (0.15 + 0.1 * (n.y * 0.5 + 0.5)) * mix(1.0, orbit.w, ${literal(v.corners)}); c = own * (bright * warm + sunny + ambient);
    float edge = max(1.0 - clamp(-dot(n, rd), 0.0, 1.0), 0.0), glance = 0.04 + 0.96 * edge * edge * edge * edge * edge;
    c += 2.0 * glance * (pow(max(dot(n, normalize(spot - rd)), 1e-6), ${literal(v.shininess)}) * bright * warm + pow(max(dot(n, normalize(sun - rd)), 1e-6), ${literal(v.shininess)}) * sunny);`}
  }
`, finish = `${through(false)}  c = clamp(c, 0.0, 8.0);
${v.hueAmount > 0 ? `  {   // around the colour wheel
    vec3 y = vec3(dot(c, vec3(0.299, 0.587, 0.114)), dot(c, vec3(0.596, -0.274, -0.322)), dot(c, vec3(0.211, -0.523, 0.312))); float i = y.y * hue.x - y.z * hue.y, q = y.y * hue.y + y.z * hue.x;
    c = mix(c, clamp(vec3(y.x + 0.956 * i + 0.621 * q, y.x - 0.272 * i - 0.647 * q, y.x - 1.106 * i + 1.703 * q), 0.0, 1.0), ${literal(v.hueAmount)});
  }` : ''}
  c = mix(vec3(dot(c, vec3(0.2126, 0.7152, 0.0722))), c, ${literal(v.saturation)}${v.pulseAmount > 0 ? ` * (1.0 + ${literal(0.5 * v.pulseAmount)} * sin(6.2831853 * ${literal(v.pulseRate)} * time))` : ''}); c = (c - 0.5) * ${literal(v.contrast)} + 0.5;   // the app's Pulse swells the colours and lets them go
${through(true)}
${v.bloomStrength > 1e-3 ? `  { float bright = dot(c, vec3(0.299, 0.587, 0.114)), from = ${literal(0.52 - 0.3 * v.bloomStrength)}, amount = smoothstep(from - 0.18, from + 0.18, bright) * ${literal(0.18 + 1.25 * v.bloomStrength)};
    ${passing ? `if (hit) amount += smoothstep(0.04, 0.35, clamp(passing.x * ${literal(v.bloomPassing)}, 0.0, 1.0)) * ${literal(0.25 + 0.95 * v.bloomStrength)};` : ''}
    c += mix(${vec(v.bloom)}, clamp(c + 0.08, 0.0, 1.0), 0.35) * amount; }` : ''}
  c *= ${literal(1 + v.highlights)}; c = mix(vec3(dot(c, vec3(0.299, 0.587, 0.114))), c, 1.0 + (1.0 - max(c.r, max(c.g, c.b))) * ${literal(v.vibrance)}); c += ${literal(v.shadows)} * (1.0 - c);
${Math.abs(v.curve) > 1e-3 ? `  { vec3 d = c - 0.5; c = sign(d) * 0.5 * pow(abs(d) * 2.0, vec3(${literal(1 / (1 + 0.7 * v.curve))})) + 0.5; }` : ''}
${v.vignette > 1e-3 ? `  { vec2 at = clamp(0.5 + 0.5 * (vec2(dot(rd, right), dot(rd, up)) / max(dot(rd, forward), 1e-6) - lean) / span, 0.0, 1.0), q = at * (1.0 - at); c *= mix(1.0, 0.5 + 0.5 * pow(max(16.0 * q.x * q.y, 1e-4), 0.2), ${literal(v.vignette)}); }` : ''}
  c = max(c, 0.0); c = mix(min(c, 1.0), clamp(c * (2.51 * c + 0.03) / (c * (2.43 * c + 0.59) + 0.14), 0.0, 1.0), ${literal(v.tonemap)}); c = clamp(pow(max(c, 1e-4), vec3(${literal(v.gamma)})), 0.0, 1.0);
${bounds?.fade > 0 ? `  if (hit) c *= 1.0 - smoothstep(${literal(-bounds.fade)}, 0.0, ${edgeAt}(eye + t * rd - ${vec(bounds.centre)}, ${literal(bounds.radius)}, ${literal(bounds.shape)}));` : ''}
  shown = vec4(c, 1);   // linear light: the picture is stored as sRGB
`;
  const assemble = ({ outputs = '', pixel = 'ivec2 id = ivec2(gl_FragCoord.xy);', handOn = '' } = {}) => `${space}
uniform sampler2D cleared; layout(location = 0) out vec4 shown;${outputs}
${helpers}void main() {
  ${pixel}${follow}${shade}${finish}${handOn}}`;
  const picture = assemble();
  // The same for the fragments engine (fragments/renderer.js): `stride` 2 draws every second pixel each way, and how far each ray went is handed on.
  const sampled = assemble({ outputs: ' layout(location = 1) out float reached; uniform int stride;', pixel: 'ivec2 id = ivec2(gl_FragCoord.xy) * stride;', handOn: '  reached = hit ? t : 0.0;\n' });
  const isMoving = v.cycling !== 0 || (v.pulseAmount > 0 && v.pulseRate !== 0) || (v.hueAmount > 0 && v.hueSpeed !== 0) || [surface, ...atmospheres].some((e) => e && /\.\s*time\b/.test(e.file.source));
  return { blocks, picture, sampled, filter: filterFor(scene), isMoving };
}
