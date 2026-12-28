// A scene's costly settings, changed from the address of a testing page, to see what each one costs.
// The published page takes none of them. testing.html lists them with links.
//
//   steps=120      the most steps a ray takes (the viewer's own limit: 1000 on a flat screen, 400 in a headset)
//   hit=1          Hit Distance: how close to a surface a ray stops
//   iterations=4   the formula's Iterations
//   colors=4       Color Iterations
//   transforms=0   leaves out the scene's transformations
//   shadows=0      no shadow rays
//   ao=0           no Ambient Occlusion
//   glow=0, fog=0  leaves out Glow, Fog
//   filter=0       leaves out Convolution and Edge Detection

export const isTesting = typeof location !== 'undefined' && /\/(webgl2|webgpu)\/(index\.html)?$/.test(location.pathname), asked = new URLSearchParams(isTesting ? location.search : '');
const number = (name, low, high) => { const x = asked.has(name) ? Number(asked.get(name)) : NaN; return Number.isFinite(x) ? Math.min(Math.max(x, low), high) : null; }, isOff = (name) => asked.get(name) === '0';

/// `perf=1`: the page draws every frame at the screen's own resolution and full detail, and says how fast. performance.html runs it.
export const isMeasured = asked.get('perf') === '1';
/// `at=2.5`: an animation stands still half way from its third keyframe to the one after, to look at one spot of it.
export const at = isTesting && asked.has('at') && Number(asked.get('at')) >= 0 ? Number(asked.get('at')) : null;
/// The most steps a ray takes, or null for the viewer's own limit.
export const steps = number('steps', 16, 2000);
export const isChanged = ['steps', 'hit', 'iterations', 'colors', 'transforms', 'shadows', 'ao', 'glow', 'fog', 'filter'].some((name) => asked.has(name));

/// Changes a scene file's contents, before it is read, as the address asks.
export function change(body) {
  if (!isChanged) return body; const made = structuredClone(body), off = (effect) => { if (made[effect]) made[effect].enabled = false; };
  const hit = number('hit', 0.05, 8), iterations = number('iterations', 2, 40), colors = number('colors', 1, 40);
  if (hit !== null) ((made.sceneState ??= {}).quality ??= {}).hitDistance = hit;
  if (iterations !== null) made.fractalIterations = Math.round(iterations);
  if (colors !== null) made.colorIterations = Math.round(colors);
  if (isOff('transforms')) made.spaceWarpOps = [];
  if (isOff('shadows')) made.withoutShadows = true;
  if (isOff('ao')) made.aoStrength = 0;
  if (isOff('glow')) off('glowEffect'); if (isOff('fog')) off('fogEffect');
  if (isOff('filter')) { off('convolutionEffect'); off('edgeDetectionEffect'); }
  return made;
}
