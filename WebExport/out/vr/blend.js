// One shader for the way from one scene to another.
//
// A scene's numbers are written into its shader. Two scenes that differ only in numbers have shaders that differ
// only there, so the shader between them is the same text with `mix(a, b, morph)` at each such place, and one
// number, `morph`, says how far along it is. Nothing here knows what any of the numbers mean.

// A number as the page writes it: bare, or in brackets with its minus.
const BARE = String.raw`(?:\d+\.\d*|\.\d+)(?:[eE][-+]?\d+)?|\d+[eE][-+]?\d+|\d+`, NUMBER = new RegExp(String.raw`\(-(?:${BARE})\)|(?<![\w.])(?:${BARE})(?![\w.])`, 'g');

/// A text as the pieces around its numbers, and the numbers.
function parts(text) {
  const around = [], numbers = []; let from = 0;
  for (const found of text.matchAll(NUMBER)) { around.push(text.slice(from, found.index)); numbers.push(found[0]); from = found.index + found[0].length; }
  around.push(text.slice(from)); return { around, numbers };
}
const isWhole = (n) => /^\(?-?\d+\)?$/.test(n), bare = (n) => n.replace(/[()]/g, '');

/// Declarations that were constants and now depend on `morph`. One inside a function only loses the word; one outside becomes
/// a variable that `main` sets first, and so does every constant after it that is made from it.
function unfix(text) {
  const loose = new Set(), first = []; let depth = 0, made = '';
  const depends = (code) => /\bmorph\b/.test(code) || [...loose].some((name) => new RegExp(`\\b${name}\\b`).test(code));
  for (const piece of text.split(/(?<=[;{}])/)) {
    const before = depth; for (const c of piece) depth += c === '{' ? 1 : c === '}' ? -1 : 0;
    const found = /^(\s*)const\s+(\w+)\s+([\s\S]*);$/.exec(piece);
    if (!found || !depends(found[3])) { made += piece; continue; }
    if (before > 0) { made += `${found[1]}${found[2]} ${found[3]};`; continue; }
    // `const float a = 1.0, b = mix(…);` is one declaration of several names
    const names = []; let level = 0, start = 0; const body = found[3];
    for (let k = 0; k <= body.length; k++) { const c = body[k]; if (c === '(' || c === '[') level++; else if (c === ')' || c === ']') level--; if (k === body.length || (c === ',' && level === 0)) { names.push(body.slice(start, k)); start = k + 1; } }
    for (const one of names) {
      const [, name, size = '', value] = /^\s*(\w+)\s*(\[[^\]]*\])?\s*=\s*([\s\S]*)$/.exec(one) ?? []; if (!name) return null;
      const count = size === '[]' ? `[${/^\s*\w+\s*\[\s*(\d*)\s*\]/.exec(value)?.[1] || (value.match(/\bvec\d\(|\bfloat\(/g) ?? []).length}]` : size;
      loose.add(name); made += `${found[1]}${found[2]} ${name}${count};`; first.push(`${name} = ${value.trim()};`);
    }
  }
  if (!first.length) return made;
  const at = made.search(/\bvoid\s+main\s*\(\s*\)\s*\{/); if (at < 0) return null;
  const open = made.indexOf('{', at) + 1; return `${made.slice(0, open)} ${first.join(' ')}${made.slice(open)}`;
}

/// The shader between two. - Returns: null where they differ in more than numbers, and so cannot be blended.
export function between(from, to) {
  if (from === to) return from; if (!from || !to) return null;
  const a = parts(from), b = parts(to); if (a.numbers.length !== b.numbers.length || a.around.some((piece, k) => piece !== b.around[k])) return null;
  let made = a.around[0];
  for (let k = 0; k < a.numbers.length; k++) {
    const x = a.numbers[k], y = b.numbers[k];
    if (x === y) made += x; else if (isWhole(x) !== isWhole(y)) return null;
    else made += isWhole(x) ? `int(round(mix(${bare(x)}.0, ${bare(y)}.0, morph)))` : `mix(${bare(x)}, ${bare(y)}, morph)`;
    made += a.around[k + 1];
  }
  const loose = unfix(made); if (loose === null) return null;
  // after the version and precision lines, which come first
  const head = /^(?:\s*(?:#version[^\n]*|precision[^;]*;)\s*)*/.exec(loose)[0];
  return `${head}\nuniform float morph;\n${loose.slice(head.length)}`;
}
