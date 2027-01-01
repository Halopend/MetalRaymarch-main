// Finds the scenes and effects on GitHub. Nothing here names a scene: what is in the examples
// folder is what the page shows, so a new file is there as soon as it is pushed.
import { EffectFile } from './effect-file.js?v=';
import { readScene, unpack } from './scene-file.js?v=';
import { readAnimation } from './animation-file.js?v=';
import { change } from './overrides.js?v=';

const APP = 'Halopend/MetalRaymarch-main', ENGINE = 'Halopend/Threshold-engine', EXAMPLES = 'Threshold/Examples/';
const raw = (repository, version, path) => `https://raw.githubusercontent.com/${repository}/${version}/${path.split('/').map(encodeURIComponent).join('/')}`;

const kept = {
  get(key) { try { return JSON.parse(localStorage.getItem(key)); } catch { return null; } },
  set(key, value) { try { localStorage.setItem(key, JSON.stringify(value)); } catch { /* a private window keeps nothing */ } },
};

/// Everything in a repository at a version: { version, files: [{ path, sha }], links: { path: version } }.
async function tree(repository, version) {
  const key = `threshold-files:${repository}@${version}`, isFixed = /^[0-9a-f]{40}$/.test(version), last = kept.get(key);
  if (last && (isFixed || Math.abs(Date.now() - last.at) < 60000)) return last;   // the front page and the viewer in it ask at once
  let problem;
  try {
    const answer = await fetch(`https://api.github.com/repos/${repository}/git/trees/${encodeURIComponent(version)}?recursive=1`, { headers: { accept: 'application/vnd.github+json' }, cache: 'no-cache' });
    if (answer.ok) {
      const body = await answer.json();
      const found = { version, at: Date.now(), files: body.tree.filter((e) => e.type === 'blob' && /\.thresh(x|fx|anim)?$/.test(e.path)).map(({ path, sha }) => ({ path, sha })), links: Object.fromEntries(body.tree.filter((e) => e.type === 'commit').map((e) => [e.path, e.sha])) };
      kept.set(key, found); return found;
    }
    problem = answer.status === 403 || answer.status === 429 ? 'GitHub answers only 60 questions an hour from one address, and they are used up. Try again later.' : `GitHub answered ${answer.status}.`;
  } catch { problem = 'GitHub cannot be reached.'; }
  if (last) return { ...last, isOld: true };   // what it said last time
  throw new Error(problem);
}

async function read(url, how) {
  const answer = await fetch(url); if (!answer.ok) throw new Error(`GitHub has no ${decodeURIComponent(url.split('/').pop())} (${answer.status}).`); return answer[how]();
}

/// The name a file's own name says, without the tag the app puts behind it.
const title = (path) => path.split('/').pop().replace(/\.[^.]*$/, '').replace(/_[0-9A-F]{8}$/, '').replace(/_/g, ' ');
/// A name without its spaces, marks and capitals, to compare.
const plain = (name) => name.toLowerCase().replace(/[^a-z0-9]/g, '');

export class Library {
  /// - Parameter version: a branch, a tag or a commit of the app's repository.
  static async open(version) {
    const made = new Library(), app = await tree(APP, version), engine = await tree(ENGINE, app.links.Engine ?? 'main');
    made.isOld = !!app.isOld;
    made.scenes = app.files.filter(({ path }) => path.startsWith(EXAMPLES) && /\.thresh(x|anim)?$/.test(path)).map(({ path, sha }) => {
      const id = path.slice(EXAMPLES.length); return { id, isAnimation: path.endsWith('.threshanim'), folder: id.includes('/') ? id.slice(0, id.lastIndexOf('/')) : '', name: title(path), sha, url: raw(APP, version, path) };
    }).sort((a, b) => a.name.localeCompare(b.name));
    made.effectAddresses = [...engine.files.filter(({ path }) => path.startsWith('Formulas/')).map(({ path: p }) => raw(ENGINE, engine.version, p)), ...app.files.filter(({ path }) => path.startsWith(EXAMPLES)).map(({ path: p }) => raw(APP, version, p))].filter((u) => u.endsWith('.threshfx'));
    return made;
  }
  /// The effect files at these addresses, each read once and only when it is asked for.
  async read(addresses) {
    this.files ??= new Map();
    const all = await Promise.allSettled(addresses.map((url) => {
      if (!this.files.has(url)) { const file = read(url, 'json').then((body) => new EffectFile(body)); this.files.set(url, file); file.catch(() => this.files.delete(url)); }
      return this.files.get(url);
    }));
    const failed = all.filter((r) => r.status === 'rejected'); if (failed.length) console.warn('Some effect files could not be read', failed.map((r) => r.reason.message));
    return all.filter((r) => r.status === 'fulfilled').map((r) => r.value);
  }
  /// The first file that fits. Only a file knows its id, but its own name mostly says what is in it: those with one of these names are read first,
  /// then those that begin with one ("Metallic Surface" for Metallic), and the others only if none of them is it.
  async find(names, fits) {
    const wanted = names.filter(Boolean).map(plain), called = (url) => plain(title(decodeURIComponent(url)));
    const tiers = [(url) => wanted.includes(called(url)), (url) => wanted.some((name) => called(url).startsWith(name)), () => true];
    for (const isLikely of tiers) { const found = (await this.read(this.effectAddresses.filter(isLikely))).find(fits); if (found) return found; }
    return null;
  }
  /// The file a scene means. Its own copy, where it carries one, comes before the one in the repository.
  async effect(wanted) {
    if (wanted.source ?? wanted.metalSource) return new EffectFile(wanted);
    const { kind, id, name } = wanted, isNamed = (f) => f.kind === kind && !!name && f.name === name;
    return (id && await this.find([name, id.split('.').pop()], (f) => f.kind === kind && f.id === id)) || this.find([name], isNamed);
  }
  /// The formulas that a scene's own calls. What its file defines itself is not one of them.
  async helpers(formula) {
    if (!formula) return [];
    const names = (pattern) => [...formula.source.matchAll(pattern)].map((m) => m[1]), own = new Set(names(/\b(?!return\b)\w+\s+(DE_\w+?)(?:_Dist)?\s*\(/g)), called = names(/\b(DE_\w+?)(?:_Dist)?\s*\(/g).filter((name) => !own.has(name)), named = formula.dependencies.map((name) => `DE_${name}`), all = new Map([...called, ...named].map((entry) => [entry.toLowerCase(), entry])); all.delete(formula.entry.toLowerCase());
    return (await Promise.all([...all].map(([lower, entry]) => this.find([entry.slice(3)], (f) => f.kind === 'fractal' && f.entry.toLowerCase() === lower)))).filter(Boolean);
  }
  /// An animation, read: scenes in a row, each with the formulas its own may call.
  async animation(entry) {
    const animation = await readAnimation(await unpack(await read(entry.url, 'arrayBuffer')), (wanted) => this.effect(wanted));
    for (const k of animation.keyframes) k.scene = { ...k.scene, helpers: await this.helpers(k.scene.formula) }; return animation;
  }
  /// A scene, read, with the formulas its own may call. An animation gives its first scene.
  async scene(entry) {
    if (entry.isAnimation) return (await this.animation(entry)).keyframes[0].scene;
    const scene = await readScene(change(await unpack(await read(entry.url, 'arrayBuffer'))), (wanted) => this.effect(wanted));
    return { ...scene, helpers: await this.helpers(scene.formula) };
  }
}
