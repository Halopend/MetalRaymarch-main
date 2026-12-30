// "How was this made?": the address of the step by step page for a scene, with the numbers it has right now.
// That page knows the formulas below. A scene with another one, or with none, has no such address,
// and neither has one with space transforms, which that page does not show.
const PAGES = { Kleinian: 'kleinian', 'Theli Pseudo Kleinian': 'theli', 'Pseudo Knightyan': 'knightyan', Mandelbox: 'mandelbox', 'Menger Sponge': 'menger', 'Menger Sphere': 'mengersphere', Octahedron: 'octahedron', Mandelbulb: 'mandelbulb', 'Quaternion Julia': 'julia', 'Uniform Polychora': 'polychora' };
const short = (numbers) => { const all = Array.from(numbers, (x) => +(+x).toFixed(5) + 0); while (all.length > 1 && !all.at(-1)) all.pop(); return all.join(); };

/// - Parameter scene: { formula: its name, name, parameters, iterations, isMoved: whether space transforms come before the formula, view: { rotation, position, size, clearing } or none }.
export function addressFor({ formula, name, parameters, iterations, isMoved, view }) {
  if (isMoved) return null; const key = Object.hasOwn(PAGES, formula ?? '') ? PAGES[formula] : null; if (!key) return null;
  const to = new URL('../experiments/formula.html', import.meta.url); to.search = ''; const ask = to.searchParams;
  ask.set('formula', key); ask.set('of', name); ask.set('n', short(parameters)); ask.set('it', iterations);
  if (view) ask.set('view', [...view.rotation, ...view.position, view.size, view.clearing || 0.05].map((x) => +x.toFixed(5)).join());
  return to.href;
}
/// The same for a scene as the reader gives it. Numbers that a hand has moved in VR, or that a page passes, take the place of the file's.
export function howMade(scene, { name = scene?.name, parameters, size = scene?.size } = {}) {
  if (!scene?.formula) return null; const p = Array.from(parameters ?? scene.parameters);
  if (!parameters) for (const h of scene.held ?? []) h.indices.forEach((k, i) => { p[k] = h.values[i]; });
  return addressFor({ formula: scene.formula.name, name, parameters: p, iterations: scene.iterations, isMoved: scene.isMoved, view: { rotation: scene.rotation, position: scene.position, size, clearing: scene.clearing?.radius } });
}
/// Keeps a link's address up to date: it is asked for anew just before the link is used.
export function keep(link, ask) {
  const now = () => { const href = ask(); link.hidden = !href; if (href) link.href = href; };
  for (const name of ['pointerenter', 'pointerdown', 'focus', 'click', 'contextmenu']) link.addEventListener(name, now); now(); return now;
}
