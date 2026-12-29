// The front page's scenes: the examples folder as a gallery, and one of them live behind the headline.
import { Library } from './vr/repo.js?v=';
import { still } from './vr/still.js?v=';

const $ = (id) => document.getElementById(id), element = (tag, set, ...inside) => { const made = Object.assign(document.createElement(tag), set); made.append(...inside); return made; };
const place = (s) => `#${s.id.split('/').map(encodeURIComponent).join('/')}`, stage = $('stage'), drawn = new Map();
let library, shown;
// The viewer behind the headline says where the step by step page has the scene it shows.
// ── Saved views ──
// A view is how a scene is turned, sized and moved in the hero: eight numbers, written `x,y,z,w,size,x,y,z`. `views.json` holds the view each scene opens on,
// by the scene's file; an address's `?view=` says it for the scene that address names. With `?save` in the address there is a "Save this view" button.
let views = {}; try { const got = await fetch('views.json'); if (got.ok) views = await got.json(); } catch { /* no saved views */ }
const read = (text) => { const view = String(text ?? '').split(',').map(Number); return view.length === 8 && view.every(Number.isFinite) ? view : null; };
/// What `views.json` says of a scene: `{ view, underlay }`. A scene's entry is its view alone, or `{ "view": …, "underlay": "tone" }` where the words need
/// something dark behind them: "tone" (one flat tone across), "side" (dark at the words, clear to their right) or "pane" (a pane around the words).
const said = (s) => (typeof views[s.id] === 'string' ? { view: views[s.id] } : views[s.id] ?? {});
const viewOf = (s) => (named(location.href) === s ? read(new URL(location.href).searchParams.get('view')) : null) ?? read(said(s).view);
const underlayOf = (s) => ['tone', 'side', 'pane'].find((x) => x === ((named(location.href) === s ? new URL(location.href).searchParams.get('underlay') : null) ?? said(s).underlay)) ?? '';
addEventListener('message', (e) => {
  if (e.origin !== location.origin || e.source !== stage.contentWindow || !shown || e.data?.id !== shown.id) return;
  if (e.data.kind === 'threshold-made') { const view = viewOf(shown); if (view) stage.contentWindow.postMessage({ kind: 'threshold-view', id: shown.id, view }, location.origin); }
  if (e.data.kind === 'threshold-view-now' && read(e.data.view)) {
    clearTimeout(waiting);
    const address = addressOf(shown); address.searchParams.set('view', e.data.view.map((x) => +x.toFixed(4)).join(',')); history.replaceState(null, '', address);
    // Every view saved in this browser, over the site's own, is copied as the whole of `views.json`, ready to replace that file.
    let kept = {}; try { kept = JSON.parse(localStorage.getItem('threshold-views')) ?? {}; } catch { /* none kept */ }
    kept[shown.id] = address.searchParams.get('view'); try { localStorage.setItem('threshold-views', JSON.stringify(kept)); } catch { /* private browsing */ }
    const all = { ...views }; for (const [id, view] of Object.entries(kept)) all[id] = typeof all[id] === 'object' ? { ...all[id], view } : view;
    const count = Object.keys(all).length, done = (text) => { $('keep').textContent = text; setTimeout(() => { $('keep').textContent = 'Save this view'; }, 3000); };
    (navigator.clipboard?.writeText(`${JSON.stringify(all, null, 2)}\n`) ?? Promise.reject()).then(() => done(`Saved · views.json copied (${count})`), () => done('Saved in the address'));
  }
});
// Saving is for whoever keeps the site: the button is there only with `?save` in the address.
$('keep').hidden = !new URLSearchParams(location.search).has('save');
let waiting = 0;
$('keep').addEventListener('click', () => {
  stage.contentWindow?.postMessage({ kind: 'threshold-view-asked' }, location.origin);
  clearTimeout(waiting); waiting = setTimeout(() => { $('keep').textContent = 'No answer from the scene. Reload and try again'; }, 1500);   // a viewer that is still loading, or an old copy of it
});
addEventListener('message', (e) => { if (e.origin !== location.origin || e.source !== stage.contentWindow || e.data?.kind !== 'threshold-made' || e.data.id !== shown?.id) return; $('made').hidden = !e.data.href; if (e.data.href) $('made').href = e.data.href; });

// ── A joke, kept out of the way: the site inside itself ──
// With `?recursion` in the address, or after three quick presses on the app's icon, the hero frames this page again and not the viewer,
// to DEEPEST levels. The last level frames the viewer as usual, so only one scene is ever drawn. Each level is tinted, and shows through
// less by the same step: level d lets 1 − d × STEP of its own picture through. It sits under the tints of the levels above it, so its own
// tint only has to make up the difference.
// The viewer is framed under this page's own version, so that a browser never pairs this page with a copy of the viewer it kept from before an update.
const version = new URL(import.meta.url).searchParams.get('v') ?? '';
const DEEPEST = 4, STEP = 0.15, asked = new URLSearchParams(location.search);
const depth = parent === window ? 0 : Math.min(Math.max(Math.round(Number(asked.get('within')) || 0), 0), DEEPEST), isInside = depth > 0 || asked.has('recursion');
if (depth > 0) {
  const tint = element('div', { ariaHidden: 'true' }); Object.assign(tint.style, { position: 'fixed', inset: 0, zIndex: 1000, pointerEvents: 'none', background: `rgba(255, 90, 138, ${STEP / (1 - (depth - 1) * STEP)})` }); document.body.append(tint);
}
// In the joke the frame is a browser's window, with its buttons and the address it shows.
let bar = null;
if (isInside) {
  document.querySelector('.hero').classList.add('inside'); bar = element('span', {});
  const window_ = element('div', { className: 'window' }, element('div', { className: 'bar', ariaHidden: 'true' }, element('i', {}), element('i', {}), element('i', {}), bar)); stage.before(window_); window_.append(stage);
}
if (isInside) document.querySelector('.hint').textContent = depth < DEEPEST ? `Threshold, inside Threshold · level ${depth + 1} of ${DEEPEST + 1}` : 'The bottom. Drag to turn';
{
  let presses = 0, last = 0;
  document.querySelector('.appicon').addEventListener('click', (e) => {
    presses = e.timeStamp - last < 600 ? presses + 1 : 1; last = e.timeStamp; if (presses < 3) return;
    const address = new URL(location.href); if (address.searchParams.has('recursion')) address.searchParams.delete('recursion'); else address.searchParams.set('recursion', ''); location.assign(address);
  });
}
/// What the hero frames for a scene: the viewer, or this page one level further in.
const framed = (s) => isInside && depth < DEEPEST ? `./?within=${depth + 1}&scene=${encodeURIComponent(s.id)}` : `vr/?embed&spin=0.12${version ? `&v=${version}` : ''}${place(s)}`;

/// A scene's picture: the one saved for this version of its file, or else one drawn here.
const saved = (s) => drawn.get(s) ?? `media/stills/${s.sha}.jpg`;
async function draw(s, image) {
  try { const url = drawn.get(s) ?? URL.createObjectURL(await still(library, s)); drawn.set(s, url); image.src = url; if (s === shown) $('still').src = url; } catch (problem) { console.warn(`No picture of ${s.name}`, problem); }
}

/// The scene an address names with `?scene=`, by its name or by its file, and the address that names a scene.
/// A name is written where only one scene has it, because it reads better in a link.
function named(address) {
  const asked = new URL(address).searchParams.get('scene')?.trim(); if (!asked) return null; const lower = asked.toLowerCase();
  return library.scenes.find((s) => s.id === asked) ?? library.scenes.find((s) => s.name.toLowerCase() === lower) ?? null;
}
function addressOf(s) {
  const address = new URL(location.href), isOnly = library.scenes.filter((o) => o.name.toLowerCase() === s.name.toLowerCase()).length === 1;
  address.searchParams.set('scene', isOnly ? s.name : s.id); address.searchParams.delete('view'); return address;
}

/// Puts a scene behind the headline, and in the address when a person chose it. The viewer there keeps the one before until the new one is ready.
function show(s, { isChosen = false } = {}) {
  if (isChosen && named(location.href) !== s) history.pushState(null, '', addressOf(s));
  if (s === shown) return; shown = s; document.querySelector('.hero').dataset.underlay = underlayOf(s); $('made').hidden = true; $('still').src = saved(s); $('still').hidden = false; stage.title = `Live fractal scene: ${s.name}`; $('openFull').href = `vr/${place(s)}`;
  // The frame's address is replaced, so that it adds no steps of its own to Back. Its whole address is given: a bare `#…` would be read against this page's, and load this page inside itself.
  if (bar) { const to = new URL(framed(s), location.href); bar.textContent = decodeURIComponent(`${to.host}${to.pathname}${to.search}${to.hash}`); }
  if (!stage.src) stage.src = framed(s); else if (isInside && depth < DEEPEST) stage.contentWindow.location.replace(new URL(framed(s), location.href));
  else { const to = new URL(stage.contentWindow.location.href); to.hash = place(s); stage.contentWindow.location.replace(to); }
  for (const chip of $('chips').children) chip.setAttribute('aria-pressed', String(chip.textContent === s.name));
}
$('still').addEventListener('error', () => { $('still').hidden = true; }); $('still').addEventListener('load', () => { $('still').hidden = false; });

function card(s) {
  const image = element('img', { alt: '', loading: 'lazy', width: 640, height: 360 }), button = element('button', { type: 'button', ariaLabel: `Show ${s.name} live above` }, image, element('span', { textContent: 'Show live' }));
  image.addEventListener('error', () => draw(s, image), { once: true }); image.src = saved(s);   // a lazy picture is asked for, and so drawn, only near the screen
  button.addEventListener('click', () => { show(s, { isChosen: true }); $('top').scrollIntoView(); });
  return element('article', { className: 'scene' }, button, element('a', { href: `vr/${place(s)}` }, s.name, element('span', { textContent: 'Open' })));
}

try {
  library = await Library.open('main');
  const folders = new Map(); for (const s of library.scenes) folders.set(s.folder, [...(folders.get(s.folder) ?? []), s]);
  const offered = $('chips').dataset.scenes.split(',').map((name) => library.scenes.find((s) => s.name === name.trim())).filter(Boolean);
  for (const s of offered) { const chip = element('button', { type: 'button', className: 'chip', textContent: s.name }); chip.addEventListener('click', () => show(s, { isChosen: true })); $('chips').append(chip); }
  $('gallery').replaceChildren(...[...folders].sort(([a], [b]) => (b === 'Scenes') - (a === 'Scenes') || a.localeCompare(b)).flatMap(([folder, scenes]) => [element('h3', { textContent: folder || 'Examples' }), element('div', { className: 'scenes' }, ...scenes.map(card))]));
  const first = offered[0] ?? library.scenes[0]; if (first) show(named(location.href) ?? first);
  addEventListener('popstate', () => { const s = named(location.href) ?? first; if (s) show(s); });   // Back and Forward go through the scenes chosen
} catch (problem) { console.error(problem); $('gallery').replaceChildren(element('p', { className: 'sub', textContent: `The scenes cannot be listed. ${problem.message}` })); }
