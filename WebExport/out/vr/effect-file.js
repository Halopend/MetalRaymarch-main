// Reads a `.threshfx` file: a formula, a surface effect or an atmosphere, with its Metal source and
// the controls that source declares. Both versions of the format, and the same object inside a scene.
// This follows the engine's FormulaFile.swift, Surface.swift and Atmosphere.swift.

const PREFIX = { fractal: 'DE_', surface: 'Surface_', atmosphere: 'Atmosphere_' };

export class EffectFile {
  constructor(file) {
    const body = file.effect ?? file.formula ?? file, kind = body.kind ?? 'fractal', source = body.source ?? body.metalSource;
    const entry = body.entry ?? (body.functionStem && PREFIX[kind] + body.functionStem);
    if (!source || !/^[A-Za-z_]\w*$/.test(entry ?? '') || !PREFIX[kind]) throw new Error('This is not an effect file.');
    if ((body.abi ?? body.shaderContract?.version ?? 1) !== 1) throw new Error(`${body.name} needs a newer version of this page.`);
    const says = (word) => new RegExp(String.raw`^\s*//\s*@${word}\b`, 'm').test(source), reads = (name) => new RegExp(String.raw`\.\s*${name}\b`).test(source);
    Object.assign(this, { id: body.id, name: body.name, kind, entry, source, iterations: body.defaultIterations });
    this.parameters = body.params ? body.params.filter((p) => !p.isHidden).map((p) => [p.index, p.default, p.min, p.max]) : declared(source);
    this.held = kind === 'fractal' ? heldBy(body.params?.map((p) => [p.index, p.name, p.min, p.max]) ?? named(source)) : [];
    // What a person can set: [{ index, name, low, high, initial, isSwitch, isHidden, isWhole }]
    this.controls = body.params ? body.params.map((p) => ({ index: p.index, name: p.name, low: p.min, high: p.max, initial: p.default, isSwitch: p.step === 1 && p.min === 0 && p.max === 1, isHidden: !!p.isHidden, isWhole: isWhole(p.step) })) : described(source);
    this.dependencies = body.dependencies ?? body.shaderContract?.dependencies ?? [];
    // A formula: what else its file has functions for, and whether its distance jumps at each step of its scale.
    this.gathers = new RegExp(String.raw`\bfloat\s+${entry}\s*\(`).test(source);
    this.faces = source.includes('#define THRESHOLD_CUSTOM_NORMAL_GRADIENT'); this.tears = source.includes('#define THRESHOLD_CUSTOM_RADIAL_REPEAT');
    // Many files say how to march, only to be quick. One that also brings the direction it is shaded by was made to look as those steps leave it.
    const march = this.faces && (body.marchProfile ?? body.shaderContract?.marchProfile), near = march?.hitThresholdScale ?? 1;
    this.steps = march ? { start: march.startDistance ?? 0.05, floor: 0.0005 * near, slope: 0.0008 * near } : null;
    // An effect: what it asks to know.
    this.readsPassing = reads('(glow|steps)'); this.readsShadows = says('shadows'); this.readsOrbit = reads('trap'); this.readsOpenness = reads('openness'); this.followsGrade = says('graded');
    const sun = /^\s*\/\/\s*@sun\s+(\S+)\s+(\S+)\s+(\S+)/m.exec(source)?.slice(1).map(Number); this.sun = sun?.every(Number.isFinite) && sun.some((x) => x) ? sun : null;
  }
  /// Its 16 numbers. One that is not given takes its default.
  values(given) {
    const all = Array(16).fill(0); for (const [index, initial] of this.parameters) all[index] = initial;
    for (const [index, value] of Object.entries(given ?? [])) if (index < 16 && Number.isFinite(value)) all[index] = value;
    return all;
  }
}

/// `// @param 0 "Name" default=1 min=0 max=2`
function declared(source) {
  const all = new Map();
  for (const [, index, words] of source.matchAll(/^[ \t]*\/\/[ \t]*@param[ \t]+(\d+)[ \t]+"(?:[^"\\]|\\.)+"(.*)$/gm)) {
    const value = (key) => Number(new RegExp(`(?:^|\\s)${key}=(\\S+)`).exec(words)?.[1]), [initial, low, high] = ['default', 'min', 'max'].map(value);
    if (index < 16 && !all.has(index) && !/(^|\s)hidden(\s|$)/.test(words) && low < high && Number.isFinite(initial)) all.set(index, [Number(index), Math.min(Math.max(initial, low), high)]);
  }
  return [...all.values()];
}

/// The same lines with all they say.
function described(source) {
  return [...source.matchAll(/^[ \t]*\/\/[ \t]*@param[ \t]+(\d+)[ \t]+"((?:[^"\\]|\\.)+)"(.*)$/gm)].map(([, index, name, words]) => {
    const [initial, low, high, step] = ['default', 'min', 'max', 'step'].map((key) => Number(new RegExp(`(?:^|\\s)${key}=(\\S+)`).exec(words)?.[1])), has = (word) => new RegExp(`(^|\\s)${word}(\\s|$)`).test(words);
    return { index: Number(index), name, low, high, initial, isSwitch: has('bool') || (step === 1 && low === 0 && high === 1), isHidden: has('hidden'), isWhole: isWhole(step) };
  });
}

/// Whole-number steps mark counts. The app keeps those in their range, and lets every other number go past its own.
const isWhole = (step) => step >= 1 && step === Math.round(step);

/// `[index, name, min, max]` for every control a source declares.
function named(source) {
  return [...source.matchAll(/^[ \t]*\/\/[ \t]*@param[ \t]+(\d+)[ \t]+"((?:[^"\\]|\\.)+)"(.*)$/gm)].map(([, index, name, words]) => [Number(index), name, ...['min', 'max'].map((key) => Number(new RegExp(`(?:^|\\s)${key}=(\\S+)`).exec(words)?.[1]))]);
}
/// The three numbers each hand's middle finger moves in a headset: a formula's "… Min X, Y, Z" for the left hand and "… Max X, Y, Z" for the right,
/// which is what the app gives its Kleinian. `[{ hand, name, indices, low, high }]`
function heldBy(controls) {
  const groups = new Map();
  for (const [index, name, low, high] of controls) {
    const m = /^(.*?)[\s._-]*([XYZ])$/i.exec(name.trim()); if (!m || !(index < 16) || !(low < high)) continue;
    const group = groups.get(m[1]) ?? groups.set(m[1], { name: m[1], indices: [], low, high }).get(m[1]); group.indices['xyz'.indexOf(m[2].toLowerCase())] = index; group.low = Math.min(group.low, low); group.high = Math.max(group.high, high);
  }
  const whole = [...groups.values()].filter((g) => [0, 1, 2].every((k) => g.indices[k] !== undefined)), find = (word) => whole.find((g) => new RegExp(`\\b${word}(s|imum)?\\b`, 'i').test(g.name));
  return [['left', find('min')], ['right', find('max')]].filter(([, g]) => g).map(([hand, g]) => ({ hand, ...g }));
}

/// The files a formula calls, then its own, as one source. A file names the ones it needs, or, from before files did that, simply calls them.
export function withHelpers(file, all) {
  const formulas = all.filter((f) => f.kind === 'fractal' && f.entry !== file.entry), needed = formulas.filter((f) => new RegExp(`\\b${f.entry}(_Dist)?\\s*\\(`).test(file.source));
  for (const name of file.dependencies) {
    const found = formulas.find((f) => f.entry.toLowerCase() === `de_${name.toLowerCase()}`); if (!found) throw new Error(`${file.name} needs the formula "${name}".`);
    if (!needed.includes(found)) needed.push(found);
  }
  return [...needed, file].map((f) => f.source).join('\n');
}
