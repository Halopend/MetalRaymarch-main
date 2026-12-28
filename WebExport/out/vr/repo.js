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
  /// Every effect file there is. A scene says which by its id, and only the files know theirs.
  effects() {
    return this.reading ??= Promise.allSettled(this.effectAddresses.map(async (url) => new EffectFile(await read(url, 'json')))).then((all) => {
      const failed = all.filter((r) => r.status === 'rejected'); if (failed.length) { this.reading = null; console.warn('Some effect files could not be read', failed.map((r) => r.reason.message)); }
      return all.filter((r) => r.status === 'fulfilled').map((r) => r.value);
    });
  }
  /// The file a scene means. Its own copy, where it carries one, comes before the one in the repository.
  async effect(wanted) {
    if (wanted.source ?? wanted.metalSource) return new EffectFile(wanted);
    const all = (await this.effects()).filter((f) => f.kind === wanted.kind);
    return all.find((f) => f.id === wanted.id) ?? all.find((f) => wanted.name && f.name === wanted.name) ?? null;
  }
  /// An animation, read: scenes in a row, each with the formulas its own may call.
  async animation(entry) {
    const animation = await readAnimation(await unpack(await read(entry.url, 'arrayBuffer')), (wanted) => this.effect(wanted)), helpers = await this.effects();
    for (const k of animation.keyframes) k.scene = { ...k.scene, helpers: k.scene.formula ? helpers : [] }; return animation;
  }
  /// A scene, read, with the formulas its own may call. An animation gives its first scene.
  async scene(entry) {
    if (entry.isAnimation) return (await this.animation(entry)).keyframes[0].scene;
    const scene = await readScene(change(await unpack(await read(entry.url, 'arrayBuffer'))), (wanted) => this.effect(wanted));
    return { ...scene, helpers: scene.formula ? await this.effects() : [] };
  }
}
