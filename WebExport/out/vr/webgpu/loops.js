// Writes naga's loops back as loops a graphics compiler can see through.
//
// naga turns every `for` of a formula into an endless loop with its test inside, and keeps the number of turns in a
// variable. Metal's compiler then no longer unrolls it, and the same rays cost up to twice as much: 18 against 9 ms in Goop.
// A browser also counts the turns of a loop without a plain end, in 64 bits. So each loop is given here, where its text
// allows it: a plain start and end, and any other test (`&& r < 60.0`) at the end of a turn instead of its beginning.
const MOST_TURNS = 65536, FIXED = /^(-?\d+i|true|false)$/, WHOLE = /^-?\d+i$/;

/// A loop whose turns cannot be told gets a limit that no formula reaches, which spares it the browser's count.
export function bounded(wgsl) {
  const lines = settled(wgsl).split('\n').filter((line) => line.trim()); let made = 0;
  for (let at = 0; at < lines.length; at++) {
    const pad = /^(\s*)loop \{$/.exec(lines[at])?.[1]; if (pad === undefined) continue;
    const end = lines.indexOf(`${pad}}`, at), step = lines.indexOf(`${pad}    continuing {`, at), hasStep = step >= 0 && step < end, body = lines.slice(at + 1, hasStep ? step : end), steps = hasStep ? lines.slice(step + 1, lines.indexOf(`${pad}    }`, step)) : [];
    if (body.some((line) => line.trim() === 'continue;')) continue;   // it would skip the step
    const turn = `turn_${made++}`, known = counted(lines, at, body, steps);
    const text = !known ? [`${pad}for (var ${turn} = 0i; ${turn} < ${MOST_TURNS}i; ${turn}++) {`, ...body, ...steps, `${pad}}`] : (() => {
      const { i, start, than, limit, by, test, condition, rest, isAlone } = known, loop = (...inside) => [`${pad}for (var ${turn} = ${start}; ${turn} ${than} ${limit}; ${turn}${by}) {`, `${pad}    ${i} = ${turn};`, ...inside, `${pad}}`];
      return isAlone ? loop(...rest, ...steps) : [`${pad}{`, ...test, `${pad}if ${condition} {`, ...loop(...rest, ...steps, `${pad}    {`, ...test, `${pad}    if !${condition} { break; }`, `${pad}    }`), `${pad}}`, `${pad}}`];
    })();
    lines.splice(at, end - at + 1, ...text);
  }
  return lines.join('\n');
}

/// What a loop counts, where that can be told from its text: `i` from `start` to `limit`, one at a time.
function counted(lines, at, body, steps) {
  const [, i, sign] = /^\s*let \w+ = (\w+);\s*\1 = \(\w+ ([+-]) 1i\);$/.exec(steps.join(' ')) ?? [], head = body.findIndex((line) => !/^\s*let /.test(line)); if (!i || head < 0) return null;
  const [, condition] = /^if !(\(.*\)) \{$/.exec(body[head].trim()) ?? [], [, a, than, limit] = /^\(+(\w+) ([<>]) (-?\d+i)\)[^|]*$/.exec(condition ?? '') ?? [], test = body.slice(0, head), rest = body.slice(head + 3);
  if (!a || body[head + 1].trim() !== 'break;' || body[head + 2].trim() !== '}' || than !== (sign === '+' ? '<' : '>') || !test.some((line) => line.trim() === `let ${a} = ${i};`)) return null;
  const sets = new RegExp(`^\\s*${i} = (.*);$`), names = test.map((line) => /let (\w+)/.exec(line)[1]), isRead = rest.some((line) => names.some((name) => new RegExp(`\\b${name}\\b`).test(line)));
  if (isRead || body.some((line) => sets.test(line) || line.includes(`(&${i})`))) return null;
  // It starts at the number set just before it, or at the one it was declared with if nothing has set it since.
  const before = lines.slice(lines.findLastIndex((line, k) => k < at && line.startsWith('fn ')), at), last = before.findLastIndex((line) => sets.test(line)), declared = before.map((line) => new RegExp(`^    var ${i}: i32 = (-?\\d+i);$`).exec(line)?.[1]).find(Boolean);
  const start = last < 0 ? declared : last === before.length - 1 ? sets.exec(before[last])[1] : null; if (!WHOLE.test(start ?? '')) return null;
  return { i, start, than, limit, by: sign + sign, test, condition, rest, isAlone: condition === `(${a} ${than} ${limit})` || condition === `((${a} ${than} ${limit}))` };
}

/// Writes whole numbers and switches that never change where they are read. A formula's Iterations reaches its loop through a parameter, which every call gives the same number.
/// Calls added to the text later are not seen here, so a function for those must not also be called with a fixed number or switch.
function settled(wgsl) {
  for (let round = 0; round < 6; round++) {
    const before = wgsl; wgsl = wgsl.replace(/\b(clamp|min|max)\((-?\d+)i, (-?\d+)i(?:, (-?\d+)i)?\)/g, (_, name, a, b, c) => `${name === 'clamp' ? Math.min(Math.max(a, b), c) : Math[name](a, b)}i`);
    wgsl = wgsl.split(/\n(?=fn )/).map((text) => {
      if (!text.startsWith('fn ')) return text;
      for (const [, name, value] of text.matchAll(/^    var (\w+): (?:i32|bool)(?: = (-?\d+i|true|false))?;$/gm)) {
        const sets = [...text.matchAll(new RegExp(`^\\s*${name} = (.*);$`, 'gm'))].map((m) => m[1]), [only] = value === undefined ? sets : [value];
        if (FIXED.test(only ?? '') && sets.length === (value === undefined ? 1 : 0) && !text.includes(`(&${name})`)) text = text.replace(new RegExp(`^(\\s*let \\w+ = )${name};$`, 'gm'), `$1${only};`);
      }
      for (const [line, name, value] of text.matchAll(/^\s*let (\w+) = (-?\d+i|true|false);$/gm)) text = text.replace(line, '').replace(new RegExp(`\\b${name}\\b`, 'g'), value);
      return text;
    }).join('\n');
    wgsl = wgsl.replace(/^fn (\w+)\((.*)\)( -> .*)? \{\n([\s\S]*?)\n\}$/gm, (whole, name, list, back = '', body) => {
      if (!/: (i32|bool)\b/.test(list)) return whole; const given = calls(wgsl, name);
      list.split(/, (?=\w+: )/).forEach((parameter, k) => { const [own, kind] = parameter.split(': '), [only, other] = new Set(given.map((all) => all[k])); if (/^(i32|bool)$/.test(kind) && other === undefined && FIXED.test(only ?? '')) body = body.replace(new RegExp(`^(    \\w+ = )${own};$`, 'm'), `$1${only};`); });
      return `fn ${name}(${list})${back} {\n${body}\n}`;
    });
    if (wgsl === before) break;
  }
  return wgsl;
}
/// What each call of a function gives it, as text.
function calls(wgsl, name) {
  return [...wgsl.matchAll(new RegExp(`(?<!fn )\\b${name}\\(`, 'g'))].map((found) => {
    const out = []; let at = found.index + found[0].length, from = at, deep = 0;
    for (; ; at++) { const c = wgsl[at]; if (c === ')' && !deep) return [...out, wgsl.slice(from, at)]; if (c === '(' || c === '[') deep++; else if (c === ')' || c === ']') deep--; else if (c === ',' && !deep) { out.push(wgsl.slice(from, at)); from = at + 2; } }
  });
}
