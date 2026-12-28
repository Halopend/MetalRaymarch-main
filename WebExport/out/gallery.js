// The front page's scenes: the examples folder as a gallery, and one of them live behind the headline.
import { Library } from './vr/repo.js?v=';
import { still } from './vr/still.js?v=';

const $ = (id) => document.getElementById(id), element = (tag, set, ...inside) => { const made = Object.assign(document.createElement(tag), set); made.append(...inside); return made; };
const place = (s) => `#${s.id.split('/').map(encodeURIComponent).join('/')}`, stage = $('stage'), drawn = new Map();
let library, shown;

/// A scene's picture: the one saved for this version of its file, or else one drawn here.
const saved = (s) => drawn.get(s) ?? `media/stills/${s.sha}.jpg`;
async function draw(s, image) {
  try { const url = drawn.get(s) ?? URL.createObjectURL(await still(library, s)); drawn.set(s, url); image.src = url; if (s === shown) $('still').src = url; } catch (problem) { console.warn(`No picture of ${s.name}`, problem); }
}

/// Puts a scene behind the headline. The viewer there keeps the one before until the new one is ready.
function show(s) {
  if (s === shown) return; shown = s; $('still').src = saved(s); $('still').hidden = false; stage.title = `Live fractal scene: ${s.name}`; $('openFull').href = `vr/${place(s)}`;
  if (stage.src) stage.contentWindow.location.hash = place(s); else stage.src = `vr/?embed&spin=0.12${place(s)}`;
  for (const chip of $('chips').children) chip.setAttribute('aria-pressed', String(chip.textContent === s.name));
}
$('still').addEventListener('error', () => { $('still').hidden = true; }); $('still').addEventListener('load', () => { $('still').hidden = false; });

function card(s) {
  const image = element('img', { alt: '', loading: 'lazy', width: 640, height: 360 }), button = element('button', { type: 'button', ariaLabel: `Show ${s.name} live above` }, image, element('span', { textContent: 'Show live' }));
  image.addEventListener('error', () => draw(s, image), { once: true }); image.src = saved(s);   // a lazy picture is asked for, and so drawn, only near the screen
  button.addEventListener('click', () => { show(s); $('top').scrollIntoView(); });
  return element('article', { className: 'scene' }, button, element('a', { href: `vr/${place(s)}` }, s.name, element('span', { textContent: 'Open' })));
}

try {
  library = await Library.open('main');
  const folders = new Map(); for (const s of library.scenes) folders.set(s.folder, [...(folders.get(s.folder) ?? []), s]);
  const offered = $('chips').dataset.scenes.split(',').map((name) => library.scenes.find((s) => s.name === name.trim())).filter(Boolean);
  for (const s of offered) { const chip = element('button', { type: 'button', className: 'chip', textContent: s.name }); chip.addEventListener('click', () => show(s)); $('chips').append(chip); }
  $('gallery').replaceChildren(...[...folders].sort(([a], [b]) => (b === 'Scenes') - (a === 'Scenes') || a.localeCompare(b)).flatMap(([folder, scenes]) => [element('h3', { textContent: folder || 'Examples' }), element('div', { className: 'scenes' }, ...scenes.map(card))]));
  if (library.scenes.length) show(offered[0] ?? library.scenes[0]);
} catch (problem) { console.error(problem); $('gallery').replaceChildren(element('p', { className: 'sub', textContent: `The scenes cannot be listed. ${problem.message}` })); }
