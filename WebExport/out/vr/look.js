// The look of a scene, written once: its gradient, its light, and the app's grading, as GLSL.
//
// The viewer writes a scene's numbers into the text. The engine with the app's controls (../engine/) reads them from a buffer,
// so that a slider compiles nothing: there each number has the name `look…`, and a part that may be switched off asks first.
import { literal } from './metal.js?v=';

const vec = (v) => `vec${v.length}(${v.map(literal).join(', ')})`, within = (x, low, high) => Math.min(Math.max(x, low), high);
export const STOPS = 8;   // the most a gradient has

/// The numbers of a look, as its text needs them.
export function lookNumbers({ palette: v, size }) {
  const warmth = within(v.spotWarmth, -1, 1);
  return {
    inverse: 1 / size, mix: within(v.mix, 0, 1), repeats: v.repeats, smoothing: v.smoothing,
    sun: v.sun, sunStrength: v.sunStrength, spot: v.spot, spotStrength: 0.25 * v.spotStrength, warm: [1 + 0.25 * warmth, 1, 1 - 0.45 * warmth], corners: v.corners, shininess: v.shininess,
    hueAmount: v.hueAmount, saturation: v.saturation, pulse: 0.5 * v.pulseAmount, pulseRate: v.pulseRate, contrast: v.contrast,
    bloom: v.bloom, bloomStrength: v.bloomStrength, bloomFrom: 0.52 - 0.3 * v.bloomStrength, bloomMost: 0.18 + 1.25 * v.bloomStrength, bloomPassing: v.bloomPassing, bloomHit: 0.25 + 0.95 * v.bloomStrength,
    highlights: 1 + v.highlights, vibrance: v.vibrance, shadows: v.shadows, curve: 1 / (1 + 0.7 * v.curve), vignette: v.vignette, tonemap: v.tonemap, gamma: v.gamma,
  };
}
/// The same as uniforms: their names, and a line that declares them.
export const named = (name) => `look${name[0].toUpperCase()}${name.slice(1)}`;
export const declared = (scene) => Object.entries(lookNumbers(scene)).map(([name, x]) => `uniform ${Array.isArray(x) ? `vec${x.length}` : 'float'} ${named(name)};`).join(' ') + ` uniform vec4 kStops[${STOPS}]; uniform vec2 hue, lean, span; uniform float turned;`;

/// - Parameter scene: as scene-file.js reads it.
/// - Parameter parts.surfaceAt, parts.air: the names of its surface effect and its atmospheres ({ name, late }), already written.
/// - Parameter parts.passing: whether the march counted how close a ray passed.
/// - Parameter parts.cut: how much is left of a colour at a soft cut, as GLSL, if the scene has one.
/// - Parameter parts.isLive: whether its numbers are uniforms.
/// - Returns: `gradient`, a function; `lit`, what colours a place that was hit; `finish`, what follows for every pixel. They expect
///   eye, rd, right, up, forward, t, hit, passing, time and c, and `lit` also p, n, orbit and shade.
export function lookText(scene, { surfaceAt, air, passing, cut, isLive = false }) {
  const { palette: v } = scene, numbers = lookNumbers(scene), count = v.stops.length;
  const x = Object.fromEntries(Object.entries(numbers).map(([name, value]) => [name, isLive ? named(name) : Array.isArray(value) ? vec(value) : literal(value)]));
  const when = (isOn, test, text) => isLive ? `  if (${test}) ${text}` : isOn ? `  ${text}` : '';
  const through = (late) => air.filter((a) => a.late === late).map((a) => `  c = ${a.name}(c, eye, rd, hit, t * ${x.inverse}, passing, time);\n`).join('');
  const place = ['orbit.x', 'orbit.y', `clamp(t * ${x.inverse} * 0.1, 0.0, 1.0)`, 'orbit.z', 'clamp(n.y * 0.5 + 0.5, 0.0, 1.0)', `mix(orbit.x, orbit.y, ${x.mix})`][v.mapping] ?? 'orbit.x';

  const gradient = `${isLive ? '' : `const vec4 kStops[${count}] = vec4[](${v.stops.map(vec).join(', ')});\n`}vec3 gradientAt(float t) {
  const int count = ${count}; t = clamp(t, 0.0, 1.0); if (count == 1) return kStops[0].rgb;
  float first = kStops[0].w, last = kStops[count - 1].w, x = 0.0; int a = count - 1, b = count - 1;
  if (t < first || t >= last) {
    ${v.loops ? 'b = 0; float gap = 1.0 - last + first; x = gap > 0.0 ? (t >= last ? t - last : t + 1.0 - last) / gap : 0.0;' : 'return t < first ? kStops[0].rgb : kStops[count - 1].rgb;'}
  } else for (int i = 0; i < count - 1; ++i) if (t >= kStops[i].w && t <= kStops[i + 1].w) { a = i; b = i + 1; float gap = kStops[b].w - kStops[a].w; x = gap > 0.0 ? (t - kStops[a].w) / gap : 0.0; break; }
  return mix(kStops[a].rgb, kStops[b].rgb, mix(x, x * x * (3.0 - 2.0 * x), ${x.smoothing}));
}`;

  const lit = `    vec3 own = gradientAt(fract((${place}) * ${x.repeats} + turned));
${surfaceAt ? `    c = ${surfaceAt}(own, p, n, rd, orbit, shade, time, right, up, forward);` : `    ${isLive ? '' : 'const '}vec3 sun = ${x.sun}, warm = ${x.warm};
    vec3 to = (${x.spot} - p) * ${x.inverse}; float away = max(length(to), 1e-6); vec3 spot = to / away;
    float bright = max(dot(spot, n), 0.0) * pow(away, -2.25) * ${x.spotStrength} * shade.y, sunny = max(dot(sun, n), 0.0) * ${x.sunStrength} * shade.x;
    float ambient = (0.15 + 0.1 * (n.y * 0.5 + 0.5)) * mix(1.0, orbit.w, ${x.corners}); c = own * (bright * warm + sunny + ambient);
    float edge = max(1.0 - clamp(-dot(n, rd), 0.0, 1.0), 0.0), glance = 0.04 + 0.96 * edge * edge * edge * edge * edge;
    c += 2.0 * glance * (pow(max(dot(n, normalize(spot - rd)), 1e-6), ${x.shininess}) * bright * warm + pow(max(dot(n, normalize(sun - rd)), 1e-6), ${x.shininess}) * sunny);`}
`;

  const finish = `${through(false)}  c = clamp(c, 0.0, 8.0);
${when(v.hueAmount > 0, `${x.hueAmount} > 0.0`, `{   // around the colour wheel
    vec3 y = vec3(dot(c, vec3(0.299, 0.587, 0.114)), dot(c, vec3(0.596, -0.274, -0.322)), dot(c, vec3(0.211, -0.523, 0.312))); float i = y.y * hue.x - y.z * hue.y, q = y.y * hue.y + y.z * hue.x;
    c = mix(c, clamp(vec3(y.x + 0.956 * i + 0.621 * q, y.x - 0.272 * i - 0.647 * q, y.x - 1.106 * i + 1.703 * q), 0.0, 1.0), ${x.hueAmount});
  }`)}
  c = mix(vec3(dot(c, vec3(0.2126, 0.7152, 0.0722))), c, ${x.saturation}${isLive || v.pulseAmount > 0 ? ` * (1.0 + ${x.pulse} * sin(6.2831853 * ${x.pulseRate} * time))` : ''}); c = (c - 0.5) * ${x.contrast} + 0.5;   // the app's Pulse swells the colours and lets them go
${through(true)}
${when(v.bloomStrength > 1e-3, `${x.bloomStrength} > 1e-3`, `{ float bright = dot(c, vec3(0.299, 0.587, 0.114)), from = ${x.bloomFrom}, amount = smoothstep(from - 0.18, from + 0.18, bright) * ${x.bloomMost};
    ${passing ? `if (hit) amount += smoothstep(0.04, 0.35, clamp(passing.x * ${x.bloomPassing}, 0.0, 1.0)) * ${x.bloomHit};` : ''}
    c += mix(${x.bloom}, clamp(c + 0.08, 0.0, 1.0), 0.35) * amount; }`)}
  c *= ${x.highlights}; c = mix(vec3(dot(c, vec3(0.299, 0.587, 0.114))), c, 1.0 + (1.0 - max(c.r, max(c.g, c.b))) * ${x.vibrance}); c += ${x.shadows} * (1.0 - c);
${when(Math.abs(v.curve) > 1e-3, `${x.curve} != 1.0`, `{ vec3 d = c - 0.5; c = sign(d) * 0.5 * pow(abs(d) * 2.0, vec3(${x.curve})) + 0.5; }`)}
${when(v.vignette > 1e-3, `${x.vignette} > 1e-3`, `{ vec2 at = clamp(0.5 + 0.5 * (vec2(dot(rd, right), dot(rd, up)) / max(dot(rd, forward), 1e-6) - lean) / span, 0.0, 1.0), q = at * (1.0 - at); c *= mix(1.0, 0.5 + 0.5 * pow(max(16.0 * q.x * q.y, 1e-4), 0.2), ${x.vignette}); }`)}
  c = max(c, 0.0); c = mix(min(c, 1.0), clamp(c * (2.51 * c + 0.03) / (c * (2.43 * c + 0.59) + 0.14), 0.0, 1.0), ${x.tonemap}); c = clamp(pow(max(c, 1e-4), vec3(${x.gamma})), 0.0, 1.0);
${cut ? `  if (hit) c *= ${cut};` : ''}
`;
  return { gradient, lit, finish };
}
