// Turns the Metal in Threshold's files into GLSL for WebGL 2, in the page.
//
// `.threshfx` formulas, surfaces and atmospheres are Metal source, and so are the engine's
// own transforms (engine-metal.js). GLSL ES converts nothing by itself (`2 * x` with a float
// x does not compile), so this reads the source with its types and writes every conversion
// out. It knows the part of the language the format allows: functions, structs, constants,
// macros, templates over numbers, references, and pointers to a scene's numbers.
//
// A `constant float*` is a place in the scene's list of numbers, known while translating. Its
// function is written once for each place it is called with, with the numbers in it, as
// the engine's own locked scenes are.

const TYPES = { half: 'float', float: 'float', int: 'int', uint: 'uint', bool: 'bool', void: 'void', short: 'int', ushort: 'uint', size_t: 'int' };
for (const n of [2, 3, 4]) {
  TYPES['float' + n] = TYPES['half' + n] = 'vec' + n; TYPES['int' + n] = 'ivec' + n; TYPES['uint' + n] = 'uvec' + n; TYPES['bool' + n] = 'bvec' + n;
  TYPES[`float${n}x${n}`] = 'mat' + n;
}
const QUALIFIERS = new Set(['static', 'inline', 'constant', 'thread', 'const', 'constexpr', 'device', 'FORCE_INLINE', 'volatile', 'typename']);
// Names that mean something else in GLSL. A file's own get an underscore.
const TAKEN = new Set(('input output in out inout flat smooth varying attribute uniform sample layout precision highp mediump lowp discard buffer shared coherent filter image texture active common partition ' +
  'half fixed unsigned superp extern external interface goto asm class union enum typedef template this packed resource noinline public namespace using cast sizeof row_major invariant centroid patch subroutine main ' +
  'radians degrees sin cos tan asin acos atan sinh cosh tanh pow exp log exp2 log2 sqrt inversesqrt abs sign floor trunc round ceil fract mod min max clamp mix step smoothstep length distance dot cross normalize ' +
  'reflect refract transpose determinant inverse not any all equal notEqual lessThan greaterThan lessThanEqual greaterThanEqual').split(' '));
const CONSTANTS = { M_PI_F: Math.PI, M_PI_2_F: Math.PI / 2, M_PI_4_F: Math.PI / 4, M_2_PI_F: 2 / Math.PI, M_1_PI_F: 1 / Math.PI, M_E_F: Math.E, M_SQRT2_F: Math.SQRT2, M_SQRT1_2_F: Math.SQRT1_2,
  M_LN2_F: Math.LN2, M_LOG2E_F: Math.LOG2E, FLT_MAX: 3.4028234e38, FLT_MIN: 1.17549435e-38, FLT_EPSILON: 1.1920929e-7, MAXFLOAT: 3.4028234e38, INFINITY: 3.4028234e38 };

/// What the output needs besides GLSL's own functions. Once a shader.
export const SUPPORT = `
float sincosOf(float x, out float c) { c = cos(x); return sin(x); }
${['float', 'vec2', 'vec3', 'vec4'].map((t) => `${t} fmodOf(${t} x, ${t} y) { return x - y * trunc(x / y); }`).join('\n')}
bvec2 both(bvec2 a, bvec2 b) { return bvec2(a.x && b.x, a.y && b.y); }
bvec3 both(bvec3 a, bvec3 b) { return bvec3(a.x && b.x, a.y && b.y, a.z && b.z); }
bvec4 both(bvec4 a, bvec4 b) { return bvec4(a.x && b.x, a.y && b.y, a.z && b.z, a.w && b.w); }
bvec2 either(bvec2 a, bvec2 b) { return not(both(not(a), not(b))); }
bvec3 either(bvec3 a, bvec3 b) { return not(both(not(a), not(b))); }
bvec4 either(bvec4 a, bvec4 b) { return not(both(not(a), not(b))); }
`;

/// A number as GLSL. Without a point or an exponent it would be an int.
export function literal(x) {
  if (!Number.isFinite(x)) x = Number.isNaN(x) ? 0 : Math.sign(x) * 3.4e38;
  const text = String(Math.fround(x));
  const s = /[.e]/.test(text) ? text : text + '.0';
  return x < 0 ? `(${s})` : s;
}

function tokenize(text) {
  const all = [], pattern = /\s+|(0[xX][0-9a-fA-F]+[uU]?|(?:\d+\.\d*|\.\d+|\d+)(?:[eE][+-]?\d+)?[fFhHuU]?)|([A-Za-z_]\w*)|(<<=|>>=|\.\.\.|::|->|\+\+|--|<<|>>|<=|>=|==|!=|&&|\|\||\+=|-=|\*=|\/=|%=|&=|\|=|\^=|[-+*\/%<>=!&|^~?:;,.(){}\[\]#])/y;
  while (pattern.lastIndex < text.length) {
    const at = pattern.lastIndex, m = pattern.exec(text);
    if (!m) throw new Error(`Unexpected character "${text[at]}"`);
    if (m[1]) all.push({ kind: 'number', text: m[1] }); else if (m[2]) all.push({ kind: 'name', text: m[2] }); else if (m[3]) all.push({ kind: 'mark', text: m[3] });
  }
  return all;
}

/// Runs the directives and expands the macros.
function preprocess(text) {
  const macros = new Map([['__METAL_VERSION__', { parameters: null, variadic: false, body: tokenize('310') }]]), out = [], live = [];
  const lines = text.replace(/\\\r?\n/g, ' ').replace(/\/\*[\s\S]*?\*\//g, ' ').replace(/\/\/[^\n]*/g, '').split('\n');
  function expand(tokens, hidden = new Set()) {
    const done = [];
    for (let i = 0; i < tokens.length; i++) {
      const token = tokens[i], macro = token.kind === 'name' && !hidden.has(token.text) ? macros.get(token.text) : undefined;
      if (!macro) { done.push(token); continue; }
      const inner = new Set(hidden).add(token.text);
      if (!macro.parameters) { done.push(...expand(macro.body, inner)); continue; }
      if (tokens[i + 1]?.text !== '(') { done.push(token); continue; }
      let depth = 0, j = i + 1; const given = [[]];
      for (; j < tokens.length; j++) {
        const t = tokens[j].text;
        if ('([{'.includes(t) && depth++ === 0) continue;
        if (')]}'.includes(t) && --depth === 0) break;
        if (t === ',' && depth === 1 && !(macro.variadic && given.length > macro.parameters.length)) given.push([]); else given.at(-1).push(tokens[j]);
      }
      const values = new Map(macro.parameters.map((name, k) => [name, expand(given[k] ?? [], hidden)]));
      if (macro.variadic) values.set('__VA_ARGS__', expand(given[macro.parameters.length] ?? [], hidden));
      done.push(...expand(macro.body.flatMap((t) => (t.kind === 'name' && values.get(t.text)) || [t]), inner)); i = j;
    }
    return done;
  }
  function holds(text) {
    const tokens = expand(tokenize(text.replace(/\bdefined\s*\(?\s*(\w+)\s*\)?/g, (_, name) => macros.has(name) ? '1' : '0'))).map((t) => t.kind === 'name' ? '0' : t.text.replace(/[uUfF]$/, ''));
    if (!tokens.every((t) => /^(\d+|0[xX][0-9a-fA-F]+|\d*\.\d*|[-+*\/%<>!()]|<=|>=|==|!=|&&|\|\|)$/.test(t))) throw new Error('Unsupported #if');
    return !!Function(`return (${tokens.join(' ')})`)();
  }
  let pending = [];
  const flush = () => { if (pending.length) { out.push(...expand(pending)); pending = []; } };
  for (const line of lines) {
    const m = /^\s*#\s*(\w+)\s*(.*)$/.exec(line), on = live.every((l) => l.on);
    if (!m) { if (on) pending.push(...tokenize(line)); continue; }
    flush(); const [, word, rest] = m;
    if (word === 'ifdef' || word === 'ifndef') { const v = on && macros.has(rest.trim()) === (word === 'ifdef'); live.push({ on: v, taken: v || !on }); }
    else if (word === 'if') { const v = on && holds(rest); live.push({ on: v, taken: v || !on }); }
    else if (word === 'elif') { const l = live.at(-1); l.on = !l.taken && holds(rest); l.taken ||= l.on; }
    else if (word === 'else') { const l = live.at(-1); l.on = !l.taken; l.taken = true; }
    else if (word === 'endif') live.pop();
    else if (!on) continue;
    else if (word === 'define') {
      const d = /^(\w+)(\(([^)]*)\))?\s*(.*)$/.exec(rest); let parameters = d[2] ? d[3].split(',').map((s) => s.trim()).filter(Boolean) : null;
      const variadic = parameters?.at(-1) === '...'; if (variadic) parameters = parameters.slice(0, -1);
      macros.set(d[1], { parameters, variadic, body: tokenize(d[4]) });
    } else if (word === 'undef') macros.delete(rest.trim());
    else throw new Error(`Unsupported #${word}`);
  }
  flush(); return out;
}

const size = (t) => /^[biu]?vec([234])$/.exec(t)?.[1] | 0;
const base = (t) => /^bvec|^bool$/.test(t) ? 'bool' : /^ivec|^int$/.test(t) ? 'int' : /^uvec|^uint$/.test(t) ? 'uint' : /^(vec|mat)|^float$/.test(t) ? 'float' : null;
const vector = (b, n) => n ? ({ float: '', int: 'i', uint: 'u', bool: 'b' })[b] + 'vec' + n : b;
const RANK = ['bool', 'int', 'uint', 'float'];
const wider = (a, b) => RANK[Math.max(RANK.indexOf(a), RANK.indexOf(b))];
const isPointer = (t) => t === 'numbers';

/// - Parameter options.prefix: goes before every name the source declares, so that two files never clash.
/// - Parameter options.numbers: what a `constant float*` points into.
/// - Parameter options.parameters: a file's 16 values, for `fp.params[i]`.
/// - Parameter options.live: for the values that change while the scene is drawn, a Map from index to the GLSL that reads it.
/// - Parameter options.outer: another translation whose functions and types this one may use.
/// - Parameter options.globals: names from outside with their GLSL types. One of the type `numbers` is where the numbers begin.
export class Translation {
  constructor({ prefix = '', numbers = [], parameters = [], live = null, outer = null, globals = {} } = {}) {
    this.prefix = prefix; this.numbers = numbers; this.parameters = parameters; this.outer = outer; this.parameter = (k) => live?.get(k) ?? literal(parameters[k] ?? 0);
    this.structs = new Map(outer?.structs); this.functions = new Map([...(outer?.functions ?? [])].map(([k, v]) => [k, [...v]])); this.templates = new Map(outer?.templates);
    this.scopes = [new Map(Object.entries(globals).map(([name, type]) => [name, type === 'numbers' ? { type, place: 0 } : { type, code: name }]))];
    if (outer) for (const [k, v] of outer.scopes[0]) if (!this.scopes[0].has(k)) this.scopes[0].set(k, v);
    this.made = new Map(); this.output = [];
  }
  get glsl() { return this.output.join('\n'); }

  add(source) { this.read(preprocess(source)); return this; }

  // ── Reading tokens ──
  peek(k = 0) { return this.tokens[this.at + k]?.text; }
  take() { const t = this.tokens[this.at++]; if (!t) throw new Error('The source ends too soon'); return t; }
  accept(text) { if (this.peek() === text) { this.at++; return true; } return false; }
  expect(text) { const t = this.take(); if (t.text !== text) throw new Error(`Expected "${text}", found "${t.text}" near "${this.tokens.slice(Math.max(0, this.at - 9), this.at + 5).map((x) => x.text).join(' ')}"`); }
  name() { const t = this.take(); if (t.kind !== 'name') throw new Error(`Expected a name, found "${t.text}"`); return t.text; }
  with(tokens, at, body) { const kept = [this.tokens, this.at]; this.tokens = tokens; this.at = at; try { return body(); } finally { [this.tokens, this.at] = kept; } }
  skipTo(open, close) { let depth = 0; do { const t = this.take().text; if (t === open) depth++; else if (t === close) depth--; } while (depth); }
  skipQualifiers() {
    for (;;) {
      const t = this.peek();
      if (QUALIFIERS.has(t)) { this.at++; }
      else if (t === '__attribute__') { this.at++; this.skipTo('(', ')'); }
      else if (['formula_support', 'metal'].includes(t) && this.peek(1) === '::') this.at += 2;
      else return;
    }
  }
  typeAt(k = 0) { const t = this.peek(k); return t === undefined ? undefined : Object.hasOwn(TYPES, t) ? TYPES[t] : this.structs.has(t) ? this.structs.get(t).code : undefined; }
  type() { this.skipQualifiers(); const t = this.typeAt(); if (!t) throw new Error(`Unknown type "${this.peek()}"`); this.at++; this.skipQualifiers(); return t; }

  // ── Names ──
  find(name) { for (let i = this.scopes.length - 1; i >= 0; i--) { const v = this.scopes[i].get(name); if (v) return v; } }
  local(name) { return TAKEN.has(name) || name.startsWith('gl_') || name.includes('__') ? name.replace(/__+/g, '_') + '_' : name; }
  declare(name, type, extra = {}) { const v = { type, code: this.local(name), ...extra }; this.scopes.at(-1).set(name, v); return v; }

  // ── The outermost level ──
  read(tokens) {
    this.with(tokens, 0, () => {
      while (this.at < this.tokens.length) {
        if (this.accept(';') || this.accept('}')) continue;
        if (this.accept('namespace')) { this.name(); this.expect('{'); continue; }   // every name here has one meaning, so its walls do nothing
        if (this.peek() === 'using') { while (this.take().text !== ';'); continue; }
        if (this.peek() === 'template') this.template();
        else if (this.peek() === 'struct') this.struct();
        else this.outermost();
      }
    });
  }
  struct() {
    this.expect('struct'); const name = this.name(), code = this.prefix + name, fields = []; this.structs.set(name, { code, fields }); this.expect('{');
    while (!this.accept('}')) {
      const type = this.type();
      do {
        const field = this.name(); let count = 0;
        if (this.accept('[')) { count = this.constant(this.expression()); this.expect(']'); }
        if (this.accept('=')) this.assignment();   // a first value: GLSL has none, and the format's files set what they read
        fields.push({ name: field, code: this.local(field), type: count ? `${type}[${count}]` : type });
      } while (this.accept(','));
      this.expect(';');
    }
    this.accept(';');
    // `params` is read from the values themselves.
    this.output.push(`struct ${code} { ${fields.filter((f) => f.name !== 'params').map((f) => { const m = /^(.*?)(\[.*)?$/.exec(f.type); return `${m[1]} ${f.code}${m[2] ?? ''};`; }).join(' ')} };`);
  }
  template() {
    this.expect('template'); this.expect('<'); const parameters = [];
    do { this.skipQualifiers(); this.at++; parameters.push(this.name()); } while (this.accept(','));
    this.expect('>'); const from = this.at; let k = from; while (this.tokens[k].text !== '(') k++;
    const name = this.tokens[k - 1].text; while (this.peek() !== '{') this.at++; this.skipTo('{', '}');
    this.templates.set(name, [...(this.templates.get(name) ?? []), { parameters, tokens: this.tokens.slice(from, this.at), owner: this }]);
  }
  outermost() {
    const start = this.at; const type = this.type(), name = this.name();
    if (this.accept('(')) {
      const parameters = this.parameterList();
      if (this.accept(';')) return;   // a prototype: what follows is read before it is used
      const from = start; this.skipTo('{', '}');
      const made = { name, type, parameters, tokens: this.tokens.slice(from, this.at), owner: this };
      this.functions.set(name, [...(this.functions.get(name) ?? []), made]);
      return;
    }
    // A constant, or several.
    this.at--;
    do {
      const own = this.name(); let whole = type;
      if (this.accept('[')) { let n = ''; if (this.peek() !== ']') n = this.constant(this.expression()); this.expect(']'); whole = `${type}[${n}]`; }
      this.expect('='); const value = this.initial(whole); const v = this.declare(own, value.type, { code: this.prefix + own });
      const m = /^(.*?)(\[.*)?$/.exec(value.type); this.output.push(`const ${m[1]} ${v.code}${m[2] ?? ''} = ${value.code};`);
    } while (this.accept(','));
    this.expect(';');
  }
  parameterList() {
    const list = [];
    if (this.accept(')')) return list;
    if (this.peek() === 'void' && this.peek(1) === ')') { this.at += 2; return list; }
    do {
      const from = this.at, type = this.type(), qualifiers = this.tokens.slice(from, this.at).map((t) => t.text); let how = 'value';
      if (this.accept('&')) how = qualifiers.includes('constant') || qualifiers.includes('const') ? 'value' : 'reference';
      else if (this.accept('*')) how = qualifiers.includes('constant') ? 'numbers' : 'pointer';
      this.skipQualifiers(); const name = this.tokens[this.at].kind === 'name' ? this.name() : '_';
      if (this.accept('[')) { while (this.take().text !== ']'); }
      if (how === 'numbers' && type !== 'float') throw new Error('Only pointers to float numbers are supported');
      list.push({ name, type: how === 'numbers' ? 'numbers' : type, how });
    } while (this.accept(','));
    this.expect(')'); return list;
  }

  /// Writes a function out, once for each set of numbers it is given, and returns its name there.
  write(f, places) {
    if (f.owner !== this) return f.owner.write(f, places);
    const key = places.join('_'); f.written ??= new Map(); if (f.written.has(key)) return f.written.get(key);
    const code = this.prefix + this.local(f.name) + (f.suffix ?? '') + (key ? `_at${key}` : ''); f.written.set(key, code);
    const scopes = this.scopes, returns = this.returns; this.scopes = [scopes[0], new Map()]; this.returns = f.type;
    try {
      this.with(f.tokens, 0, () => {
        this.type(); this.name(); this.expect('('); const parameters = this.parameterList(), signature = []; let k = 0;
        for (const p of parameters) {
          if (p.type === 'numbers') { this.scopes.at(-1).set(p.name, { type: 'numbers', place: places[k++] }); continue; }
          const v = this.declare(p.name, p.type, { isPointer: p.how === 'pointer' });
          signature.push(`${p.how === 'value' ? '' : 'inout '}${p.type} ${v.code}`);
        }
        const body = this.block(); this.output.push(`${f.type} ${code}(${signature.join(', ')}) ${body}`);
      });
    } finally { this.scopes = scopes; this.returns = returns; }
    return code;
  }
  /// The GLSL name of a function that nothing in the source calls.
  entry(name) { const f = this.functions.get(name)?.[0]; if (!f) throw new Error(`There is no function ${name}`); return this.write(f, []); }

  // ── Statements ──
  block() {
    this.expect('{'); this.scopes.push(new Map()); let text = '{\n';
    while (!this.accept('}')) text += this.statement();
    this.scopes.pop(); return text + '}\n';
  }
  statement() {
    const t = this.peek();
    if (t === '{') return this.block();
    if (this.accept(';')) return '';
    if (this.accept('if')) {
      this.accept('constexpr'); this.expect('('); const c = this.truth(this.expression()); this.expect(')'); const then = this.scoped(() => this.statement()); let text = `if (${c}) {\n${then}}\n`;
      if (this.accept('else')) text += `else {\n${this.scoped(() => this.statement())}}\n`; return text;
    }
    if (this.accept('for')) return this.scoped(() => {
      this.expect('('); let first = ';', until = '', next = '';
      if (!this.accept(';')) first = this.isDeclaration() ? this.declaration().trim() : this.expression().code + (this.expect(';'), ';');
      if (first.split(';').length > 2) throw new Error('A loop starts with variables of two kinds');
      if (!this.accept(';')) { until = this.truth(this.expression()); this.expect(';'); }
      if (!this.accept(')')) { next = this.expression().code; this.expect(')'); }
      return `for (${first} ${until}; ${next}) {\n${this.scoped(() => this.statement())}}\n`;
    });
    if (this.accept('while')) { this.expect('('); const c = this.truth(this.expression()); this.expect(')'); return `while (${c}) {\n${this.scoped(() => this.statement())}}\n`; }
    if (this.accept('do')) { const body = this.scoped(() => this.statement()); this.expect('while'); this.expect('('); const c = this.truth(this.expression()); this.expect(')'); this.expect(';'); return `do {\n${body}} while (${c});\n`; }
    if (this.accept('switch')) {
      this.expect('('); const on = this.expression(); this.expect(')'); this.expect('{'); this.scopes.push(new Map()); let text = `switch (${on.code}) {\n`;
      while (!this.accept('}')) {
        if (this.accept('case')) { text += `case ${this.convert(this.conditional(), on.type).code}:\n`; this.expect(':'); }
        else if (this.accept('default')) { this.expect(':'); text += 'default:\n'; }
        else text += this.statement();
      }
      this.scopes.pop(); return text + '}\n';
    }
    if (this.accept('return')) {
      if (this.accept(';')) return 'return;\n';
      const value = this.initial(this.returns); this.expect(';'); return `return ${value.code};\n`;
    }
    if (t === 'break' || t === 'continue') { this.at++; this.expect(';'); return t + ';\n'; }
    if (t === '(' && this.peek(1) === 'void' && this.peek(2) === ')') { this.at += 3; this.expression(); this.expect(';'); return ''; }
    if (this.isDeclaration()) return this.declaration();
    const e = this.expression(); this.expect(';'); return e.code + ';\n';
  }
  scoped(body) { this.scopes.push(new Map()); try { return body(); } finally { this.scopes.pop(); } }
  isDeclaration() {
    let k = 0; while (QUALIFIERS.has(this.peek(k)) || (['formula_support', 'metal'].includes(this.peek(k)) && this.peek(k + 1) === '::' && ++k)) k++;
    if (this.peek(k) === 'auto') return true;
    if (!this.typeAt(k) || (k === 0 && this.find(this.peek(k)))) return false;
    const next = this.tokens[this.at + k + 1]; return k > 0 || next?.kind === 'name' || next?.text === '*' || next?.text === '&';
  }
  declaration() {
    this.skipQualifiers(); const isAuto = this.accept('auto'), type = isAuto ? null : this.type(), all = [];
    do {
      const points = this.accept('*'); this.accept('&'); this.skipQualifiers(); const name = this.name();
      if (points) { this.expect('='); const v = this.assignment(); if (v.type !== 'numbers') throw new Error('Unsupported pointer'); this.scopes.at(-1).set(name, { type: 'numbers', place: v.place }); continue; }
      let whole = type;
      if (this.accept('[')) { let n = ''; if (this.peek() !== ']') n = this.constant(this.expression()); this.expect(']'); whole = `${type}[${n}]`; }
      let value = null;
      if (this.accept('=')) value = isAuto ? this.assignment() : this.initial(whole); else if (this.peek() === '{') value = this.initial(whole);
      whole = value?.type ?? whole; const v = this.declare(name, whole), m = /^(.*?)(\[.*)?$/.exec(whole);
      all.push({ type: m[1], text: `${v.code}${m[2] ?? ''}${value ? ` = ${value.code}` : ''}` });
    } while (this.accept(','));
    this.expect(';'); return all.length ? `${all[0].type} ${all.map((a) => a.text).join(', ')};\n` : '';
  }
  /// What a variable of a type starts with: a value, or a list in braces.
  initial(type) {
    if (this.peek() !== '{') return this.convert(this.assignment(), type);
    this.expect('{'); const values = [], array = /^(.*)\[(\d*)\]$/.exec(type), fields = array ? null : [...this.structs.values()].find((s) => s.code === type)?.fields;
    while (!this.accept('}')) { values.push(this.initial(array ? array[1] : fields ? fields[values.length].type : vector(base(type), 0)).code); this.accept(','); }
    if (array) return { type: `${array[1]}[${values.length}]`, code: `${array[1]}[${values.length}](${values.join(', ')})` };
    if (fields) for (const f of fields.slice(values.length)) values.push(this.zero(f.type));
    return { type, code: `${type}(${values.join(', ')})` };
  }
  zero(type) { if (base(type)) return `${type}(0)`; const s = [...this.structs.values()].find((s) => s.code === type); if (!s) throw new Error(`No empty ${type}`); return `${type}(${s.fields.map((f) => this.zero(f.type)).join(', ')})`; }

  // ── Expressions. Each is { code, type }, and `value` for a whole number that is known. ──
  constant(e) { if (e.value === undefined) throw new Error(`"${e.code}" has to be a known number`); return e.value; }
  truth(e) { return e.type === 'bool' ? e.code : `bool(${e.code})`; }
  convert(e, type) {
    if (e.type === type || !type) return e;
    if (e.type === 'braces') throw new Error('Unsupported list');
    const from = base(e.type), to = base(type), n = size(type);
    if (!from || !to || /^mat/.test(e.type) || (/^mat/.test(type)) || (size(e.type) && size(e.type) !== n)) throw new Error(`Cannot make a ${type} of a ${e.type}: ${e.code}`);
    if (!n && e.value !== undefined && to !== 'bool') return { type, code: to === 'float' ? literal(e.value) : to === 'uint' ? `${e.value}u` : String(e.value), value: to === 'float' ? undefined : e.value };
    return { type, code: `${type}(${n && !size(e.type) ? this.convert(e, to).code : e.code})` };
  }
  expression() { let e = this.assignment(); while (this.accept(',')) { const next = this.assignment(); e = { type: next.type, code: `${e.code}, ${next.code}` }; } return e; }
  assignment() {
    const left = this.conditional(), op = this.peek();
    if (!['=', '+=', '-=', '*=', '/=', '%=', '&=', '|=', '^=', '<<=', '>>='].includes(op)) return left;
    this.at++;
    if (op === '=') return { type: left.type, code: `${left.code} = ${this.initial(left.type).code}` };
    const right = this.assignment();
    if (/^mat/.test(right.type)) return { type: left.type, code: `${left.code} = ${left.code} * ${right.code}` };
    if (base(right.type) === 'float' && base(left.type) !== 'float') return { type: left.type, code: `${left.code} = ${left.type}(${this.binary(op.slice(0, -1), left, right).code})` };
    if (base(left.type) === 'bool') return { type: left.type, code: `${left.code} = ${left.code} ${op[0] + op[0]} ${this.truth(right)}` };
    return { type: left.type, code: `${left.code} ${op} ${this.convert(right, size(right.type) ? left.type : vector(base(left.type), 0)).code}` };
  }
  conditional() {
    const c = this.level(0); if (!this.accept('?')) return c;
    let a = this.assignment(); this.expect(':'); let b = this.assignment();
    if (a.type !== b.type) { const n = Math.max(size(a.type), size(b.type)), type = vector(wider(base(a.type), base(b.type)), n); a = this.convert(a, type); b = this.convert(b, type); }
    if (c.known !== undefined) return c.known ? { ...a, code: `(${a.code})` } : { ...b, code: `(${b.code})` };
    if (a.type === 'numbers') throw new Error('Unsupported choice of pointer');
    return { type: a.type, code: `(${this.truth(c)} ? ${a.code} : ${b.code})` };
  }
  static levels = [['||'], ['&&'], ['|'], ['^'], ['&'], ['==', '!='], ['<', '>', '<=', '>='], ['<<', '>>'], ['+', '-'], ['*', '/', '%']];
  level(k) {
    if (k === Translation.levels.length) return this.unary();
    let left = this.level(k + 1);
    while (Translation.levels[k].includes(this.peek())) { const op = this.take().text; left = this.binary(op, left, this.level(k + 1)); }
    return left;
  }
  binary(op, a, b) {
    if (a.type === 'numbers' || b.type === 'numbers') {
      const [p, i] = a.type === 'numbers' ? [a, b] : [b, a]; if (op !== '+' && op !== '-') throw new Error('Unsupported use of a pointer');
      return { type: 'numbers', place: p.place + (op === '+' ? 1 : -1) * this.constant(i) };
    }
    const both = [base(a.type), base(b.type)], n = Math.max(size(a.type), size(b.type));
    if (!both[0] || !both[1]) throw new Error(`Cannot use ${op} on ${a.type} and ${b.type}`);
    if (op === '&&' || op === '||') {
      if (n) return { type: 'bvec' + n, code: `${op === '&&' ? 'both' : 'either'}(${this.convert(a, 'bvec' + n).code}, ${this.convert(b, 'bvec' + n).code})` };
      return { type: 'bool', code: `(${this.truth(a)} ${op} ${this.truth(b)})` };
    }
    if (both[0] === 'bool' && both[1] === 'bool' && !n && ['==', '!=', '&', '|', '^'].includes(op)) return { type: 'bool', code: `(${a.code} ${({ '&': '&&', '|': '||', '^': '^^' })[op] ?? op} ${b.code})` };
    let shared = wider(...both); if (shared === 'bool' && !['==', '!='].includes(op)) shared = 'int';
    if (['==', '!=', '<', '>', '<=', '>='].includes(op)) {
      if (!n) {
        const known = a.value !== undefined && b.value !== undefined ? { '==': a.value === b.value, '!=': a.value !== b.value, '<': a.value < b.value, '>': a.value > b.value, '<=': a.value <= b.value, '>=': a.value >= b.value }[op] : undefined;
        return { type: 'bool', code: known === undefined ? `(${this.convert(a, shared).code} ${op} ${this.convert(b, shared).code})` : String(known), known };
      }
      const t = vector(shared, n); return { type: 'bvec' + n, code: `${({ '==': 'equal', '!=': 'notEqual', '<': 'lessThan', '>': 'greaterThan', '<=': 'lessThanEqual', '>=': 'greaterThanEqual' })[op]}(${this.convert(a, t).code}, ${this.convert(b, t).code})` };
    }
    if (/^mat/.test(a.type) || /^mat/.test(b.type)) {
      const own = (e) => /^mat|^vec/.test(e.type) ? e.code : this.convert(e, 'float').code, m = [a.type, b.type].find((t) => /^mat/.test(t));
      return { type: size(a.type) || size(b.type) ? 'vec' + n : m, code: `(${own(a)} ${op} ${own(b)})` };
    }
    if (a.value !== undefined && b.value !== undefined && !n) {
      const [x, y] = [a.value, b.value], v = ({ '+': x + y, '-': x - y, '*': x * y, '/': Math.trunc(x / y), '%': x % y, '<<': x << y, '>>': x >> y, '&': x & y, '|': x | y, '^': x ^ y })[op];
      if (Number.isInteger(v)) return { type: shared, code: shared === 'uint' ? `${v}u` : v < 0 ? `(${v})` : String(v), value: v };
    }
    if (op === '<<' || op === '>>') return { type: a.type, code: `(${a.code} ${op} ${b.code})` };
    const fit = (e) => this.convert(e, vector(shared, size(e.type))).code; return { type: vector(shared, n), code: `(${fit(a)} ${op} ${fit(b)})` };
  }
  unary() {
    const op = this.peek();
    if (op === '-' || op === '+' || op === '!' || op === '~') {
      this.at++; const e = this.unary(); if (op === '+') return e;
      if (op === '!') return size(e.type) ? { type: e.type, code: `not(${e.code})` } : { type: 'bool', code: e.known !== undefined ? String(!e.known) : `!${this.truth(e)}`, known: e.known === undefined ? undefined : !e.known };
      return { type: e.type, code: `(${op}${e.code})`, value: e.value === undefined ? undefined : op === '-' ? -e.value : ~e.value };
    }
    if (op === '++' || op === '--') { this.at++; const e = this.unary(); return { type: e.type, code: op + e.code }; }
    if (op === '&' || op === '*') { this.at++; return this.unary(); }   // only of what is passed by reference
    if (op === '(' && this.typeAt(1) && this.peek(2) === ')') { this.at++; const type = this.type(); this.expect(')'); return this.cast(type, [this.unary()]); }
    return this.postfix(this.primary());
  }
  postfix(e) {
    for (;;) {
      if (this.accept('.') || this.accept('->')) {
        const name = this.name();
        if (size(e.type)) { const s = name.replace(/[rgba]/g, (c) => 'xyzw'['rgba'.indexOf(c)]); e = { type: vector(base(e.type), s.length > 1 ? s.length : 0), code: `${e.code}.${s}` }; continue; }
        const s = [...this.structs.values()].find((s) => s.code === e.type), field = s?.fields.find((f) => f.name === name);
        if (!field) throw new Error(`${e.type} has no ${name}`);
        e = name === 'params' ? { type: 'params', code: '' } : { type: field.type, code: `${e.code}.${field.code}` };
      } else if (this.accept('[')) {
        const i = this.expression(); this.expect(']');
        if (e.type === 'params') e = i.value !== undefined ? { type: 'float', code: this.parameter(i.value) } : { type: 'float', code: `float[16](${Array.from({ length: 16 }, (_, k) => this.parameter(k)).join(', ')})[${i.code}]` };
        else if (e.type === 'numbers') { const v = this.numbers[e.place + this.constant(i)]; if (v === undefined) throw new Error('A number past the end'); e = { type: 'float', code: literal(v) }; }
        else {
          const array = /^(.*)\[\d*\]$/.exec(e.type), type = array ? array[1] : /^mat/.test(e.type) ? 'vec' + e.type[3] : size(e.type) ? base(e.type) : null;
          if (!type) throw new Error(`Cannot index a ${e.type}`); e = { type, code: `${e.code}[${i.code}]` };
        }
      } else if (this.peek() === '++' || this.peek() === '--') e = { type: e.type, code: e.code + this.take().text };
      else return e;
    }
  }
  primary() {
    const t = this.take();
    if (t.kind === 'number') {
      if (/^0[xX]/.test(t.text)) { const v = Number(t.text.replace(/[uU]$/, '')), u = /[uU]$/.test(t.text); return { type: u ? 'uint' : 'int', code: v + (u ? 'u' : ''), value: v }; }
      if (/[.eE]|[fFhH]$/.test(t.text)) return { type: 'float', code: literal(parseFloat(t.text)) };
      const v = parseInt(t.text, 10), u = /[uU]$/.test(t.text); return { type: u ? 'uint' : 'int', code: v + (u ? 'u' : ''), value: v };
    }
    if (t.text === '(') { const e = this.expression(); this.expect(')'); return e.type === 'numbers' ? e : { ...e, code: e.value !== undefined ? e.code : `(${e.code})` }; }
    if (t.kind !== 'name') throw new Error(`Unexpected "${t.text}" near "${this.tokens.slice(Math.max(0, this.at - 9), this.at + 5).map((x) => x.text).join(' ')}"`);
    if (t.text === 'true' || t.text === 'false') return { type: 'bool', code: t.text, known: t.text === 'true' };
    if (this.peek() === '::') { this.at++; return this.primary(); }   // metal::, fast::, precise::
    if (t.text === 'static_cast' || t.text === 'as_type') {
      this.expect('<'); const type = this.type(); this.expect('>'); this.expect('('); const e = this.expression(); this.expect(')');
      if (t.text === 'static_cast') return this.cast(type, [e]);
      const how = `${base(e.type)}>${base(type)}`; return { type, code: ({ 'float>int': 'floatBitsToInt', 'float>uint': 'floatBitsToUint', 'int>float': 'intBitsToFloat', 'uint>float': 'uintBitsToFloat' })[how] + `(${e.code})` };
    }
    this.at--; const type = this.typeAt(); this.at++;
    if (type && !this.find(t.text) && (this.peek() === '(' || this.peek() === '{')) { if (this.peek() === '{') return this.initial(type); this.at++; return this.cast(type, this.list()); }
    const v = this.find(t.text);
    if (v && this.peek() !== '(') return v.type === 'numbers' ? { type: 'numbers', place: v.place } : { type: v.type, code: v.code };
    if (Object.hasOwn(CONSTANTS, t.text)) return { type: 'float', code: literal(CONSTANTS[t.text]) };
    if (this.templates.has(t.text) && this.peek() === '<') {
      this.at++; const given = [];
      do { const part = this.take(); given.push(part.text === '-' ? '-' + this.take().text : part.text); } while (this.accept(',')); this.expect('>'); this.expect('(');
      const values = this.list(), choice = this.templates.get(t.text).find((c) => c.parameters.length === given.length); if (!choice) throw new Error(`No ${t.text} with ${given.length} choices`);
      choice.made ??= new Map(); const key = given.join('_'); let f = choice.made.get(key);
      if (!f) {
        const tokens = choice.tokens.flatMap((x) => { const k = x.kind === 'name' ? choice.parameters.indexOf(x.text) : -1; return k < 0 ? [x] : tokenize(given[k]); });
        this.with(tokens, 0, () => { const type = this.type(); this.name(); this.expect('('); f = { name: t.text, suffix: '_' + key.replace(/\W/g, 'm'), type, parameters: this.parameterList(), tokens, owner: choice.owner }; });
        choice.made.set(key, f);
      }
      return this.call(f, values);
    }
    if (this.accept('(')) {
      const values = this.list(), all = this.functions.get(t.text);
      if (!all) return this.builtIn(t.text, values);
      const fits = all.filter((f) => f.parameters.length === values.length), exact = fits.find((f) => f.parameters.every((p, k) => p.type === values[k].type)) ?? fits[0];
      if (!exact) throw new Error(`No ${t.text} takes ${values.length} values`); return this.call(exact, values);
    }
    throw new Error(`Unknown name "${t.text}"`);
  }
  list() { const all = []; if (this.accept(')')) return all; do all.push(this.assignment()); while (this.accept(',')); this.expect(')'); return all; }
  cast(type, values) {
    if (!values.length) return { type, code: this.zero(type) };
    if (values.length === 1 && !/^mat/.test(type)) { const e = values[0]; if (e.value !== undefined && base(type)) return this.convert(e, type); if (e.type === type) return { type, code: `(${e.code})` }; }
    if (values.length === 1 && base(type) === 'uint' && base(values[0].type) === 'float') return { type, code: `${type}(${values[0].code})` };
    return { type, code: `${type}(${values.map((e) => e.value !== undefined && base(type) === 'float' ? literal(e.value) : e.code).join(', ')})` };
  }
  call(f, values) {
    const places = [], given = [];
    f.parameters.forEach((p, k) => { if (p.type === 'numbers') { if (values[k].type !== 'numbers') throw new Error(`${f.name} needs the scene's numbers`); places.push(values[k].place); } else given.push(p.how === 'value' ? this.convert(values[k], p.type).code : values[k].code); });
    return { type: f.type, code: `${this.write(f, places)}(${given.join(', ')})` };
  }
  builtIn(name, values) {
    const n = Math.max(0, ...values.map((v) => size(v.type))), kinds = values.map((v) => base(v.type));
    const all = (type) => values.map((v) => this.convert(v, type).code), F = vector('float', n);
    const plain = (code, type = F) => ({ type, code: `${code}(${all(F).join(', ')})` });
    switch (name) {
      case 'min': case 'max': case 'clamp': { const t = vector(kinds.reduce(wider), n); return { type: t, code: `${name}(${all(t).join(', ')})` }; }
      case 'abs': case 'sign': if (kinds[0] !== 'float') return { type: values[0].type, code: `${name}(${values[0].code})` }; return plain(name);
      case 'fabs': return plain('abs'); case 'fmin': return plain('min'); case 'fmax': return plain('max');
      case 'sin': case 'cos': case 'tan': case 'asin': case 'acos': case 'atan': case 'sinh': case 'cosh': case 'tanh': case 'exp': case 'log': case 'exp2': case 'log2': case 'sqrt': case 'pow': case 'floor': case 'ceil':
      case 'trunc': case 'round': case 'fract': case 'mix': case 'step': case 'smoothstep': case 'normalize': case 'cross': case 'reflect': return plain(name);
      case 'rint': return plain('roundEven');
      case 'length': case 'distance': case 'dot': return plain(name, 'float');
      case 'atan2': return plain('atan'); case 'powr': return plain('pow'); case 'rsqrt': return plain('inversesqrt'); case 'fmod': return plain('fmodOf');
      case 'saturate': return { type: F, code: `clamp(${all(F)[0]}, 0.0, 1.0)` };
      case 'fma': { const [a, b, c] = all(F); return { type: F, code: `(${a} * ${b} + ${c})` }; }
      case 'log10': return { type: F, code: `(log(${all(F)[0]}) * 0.4342944819)` }; case 'exp10': return { type: F, code: `exp(${all(F)[0]} * 2.302585093)` };
      case 'length_squared': { const [a] = all(F); return { type: 'float', code: `dot(${a}, ${a})` }; }
      case 'distance_squared': { const [a, b] = all(F); return { type: 'float', code: `dot(${a} - ${b}, ${a} - ${b})` }; }
      case 'select': { const t = vector(wider(kinds[0], kinds[1]), n), [a, b] = [this.convert(values[0], t).code, this.convert(values[1], t).code]; return size(values[2].type) ? { type: t, code: `mix(${a}, ${b}, ${values[2].code})` } : { type: t, code: `(${this.truth(values[2])} ? ${b} : ${a})` }; }
      case 'any': case 'all': return { type: 'bool', code: size(values[0].type) ? `${name}(${this.convert(values[0], vector('bool', n)).code})` : this.truth(values[0]) };
      case 'sincos': return { type: 'float', code: `sincosOf(${this.convert(values[0], 'float').code}, ${values[1].code})` };
      case 'isnan': case 'isinf': return { type: vector('bool', n), code: `${name}(${values[0].code})` };
      case 'isfinite': return { type: 'bool', code: `!(isnan(${values[0].code}) || isinf(${values[0].code}))` };
      case 'refract': return { type: F, code: `refract(${this.convert(values[0], F).code}, ${this.convert(values[1], F).code}, ${this.convert(values[2], 'float').code})` };
      case 'transpose': return { type: values[0].type, code: `transpose(${values[0].code})` }; case 'determinant': return { type: 'float', code: `determinant(${values[0].code})` };
      default: throw new Error(`Unknown function "${name}"`);
    }
  }
}
