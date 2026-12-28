// The menu inside a headset, where the page cannot be seen: a picture of a canvas on a rectangle in the room.
import { add, cross, dot, scaled } from './scene-file.js';

const WIDTH = 900, HEIGHT = 816, WIDE = 0.75, HIGH = WIDE * HEIGHT / WIDTH, ROW = 78, TOP = 118, PAGE = 6;
const VERTEX = `#version 300 es
uniform mat4 projection, view; uniform vec3 middle, across, upwards; out vec2 at;
void main() { vec2 c = vec2(gl_VertexID & 1, gl_VertexID >> 1); at = vec2(c.x, 1.0 - c.y); gl_Position = projection * view * vec4(middle + (c.x - 0.5) * across + (c.y - 0.5) * upwards, 1); }`;
const FRAGMENT = `#version 300 es
precision highp float; uniform sampler2D picture; in vec2 at; out vec4 shown; void main() { shown = texture(picture, at); }`;

export class Panel {
  /// - Parameter act: called with 'open' and a scene, or 'reset', 'hide', 'exit', 'finer', 'coarser' and 'auto'.
  constructor(gl, act) {
    this.gl = gl; this.act = act; this.canvas = Object.assign(document.createElement('canvas'), { width: WIDTH, height: HEIGHT }); this.pen = this.canvas.getContext('2d');
    this.scenes = []; this.current = null; this.note = ''; this.detail = ''; this.isAuto = true; this.page = 0; this.isShown = true; this.hover = null; this.buttons = []; this.pointer = null; this.isStale = true;
    const program = this.program = gl.createProgram();
    for (const [kind, source] of [[gl.VERTEX_SHADER, VERTEX], [gl.FRAGMENT_SHADER, FRAGMENT]]) { const s = gl.createShader(kind); gl.shaderSource(s, source); gl.compileShader(s); gl.attachShader(program, s); }
    gl.linkProgram(program); if (!gl.getProgramParameter(program, gl.LINK_STATUS)) throw new Error(`The menu's shader does not compile: ${gl.getProgramInfoLog(program)}`);
    this.at = Object.fromEntries(['projection', 'view', 'middle', 'across', 'upwards'].map((n) => [n, gl.getUniformLocation(program, n)]));
    this.empty = gl.createVertexArray(); this.texture = gl.createTexture(); gl.bindTexture(gl.TEXTURE_2D, this.texture);
    for (const [k, v] of [[gl.TEXTURE_MIN_FILTER, gl.LINEAR], [gl.TEXTURE_MAG_FILTER, gl.LINEAR], [gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE], [gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE]]) gl.texParameteri(gl.TEXTURE_2D, k, v);
  }
  /// Puts it within reach, a little below where the wearer looks, facing them.
  place(head, forward) {
    const flat = Math.hypot(forward[0], forward[2]) || 1, ahead = [forward[0] / flat, 0, forward[2] / flat], right = cross(ahead, [0, 1, 0]);
    this.middle = add(add(head, scaled(ahead, 1)), [0, -0.38, 0]); this.normal = scaled(add(scaled(ahead, -0.88), [0, 0.47, 0]), 1); this.right = right; this.up = cross(this.normal, right);
  }
  show(changes) { Object.assign(this, changes); this.isStale = true; }
  turnToCurrent() { const i = this.scenes.indexOf(this.current); if (i >= 0) this.page = Math.floor(i / PAGE); this.isStale = true; }

  /// Where a ray meets the menu, in the canvas's pixels, or null.
  meets(origin, direction) {
    if (!this.isShown || !this.middle) return null;
    const slope = dot(direction, this.normal); if (slope >= -1e-4) return null; const t = dot(add(this.middle, scaled(origin, -1)), this.normal) / slope; if (t < 0) return null;
    const p = add(add(origin, scaled(direction, t)), scaled(this.middle, -1)), x = dot(p, this.right) / WIDE + 0.5, y = 0.5 - dot(p, this.up) / HIGH; return x >= 0 && x <= 1 && y >= 0 && y <= 1 ? [x * WIDTH, y * HEIGHT] : null;
  }
  button(at) { return at && this.buttons.find(([x, y, w, h]) => at[0] >= x && at[0] < x + w && at[1] >= y && at[1] < y + h) || null; }
  point(at) { const over = this.button(at)?.[4] ?? null; if (over !== this.hover) { this.hover = over; this.isStale = true; } }
  press(at) {
    const what = this.button(at)?.[4]; if (!what) return; const pages = Math.max(Math.ceil(this.scenes.length / PAGE), 1);
    if (what === 'earlier' || what === 'later') this.show({ page: (this.page + (what === 'later' ? 1 : pages - 1)) % pages }); else if (what.startsWith('open:')) this.act('open', this.scenes[Number(what.slice(5))]); else this.act(what);
  }

  paint() {
    const { pen } = this; this.isStale = false; this.buttons = []; pen.clearRect(0, 0, WIDTH, HEIGHT);
    const box = (x, y, w, h, fill) => { pen.beginPath(); pen.roundRect(x, y, w, h, 18); pen.fillStyle = fill; pen.fill(); }, words = (text, x, y, size, fill, width, align = 'left') => { pen.font = `600 ${size}px system-ui, sans-serif`; pen.textAlign = align; pen.textBaseline = 'middle'; pen.fillStyle = fill; let t = text; while (t.length > 1 && pen.measureText(t).width > width) t = t.slice(0, -2) + '…'; pen.fillText(t, x, y); };
    const button = (x, y, w, h, name, text, isOn, align = 'center') => { box(x, y, w, h, isOn ? '#ff5a8a' : this.hover === name ? '#3b3850' : '#1f1d2b'); words(text, align === 'center' ? x + w / 2 : x + 24, y + h / 2, 32, isOn ? '#16060c' : '#ecebf3', w - 40, align); this.buttons.push([x, y, w, h, name]); };
    box(0, 0, WIDTH, HEIGHT, '#0c0b12'); const pages = Math.max(Math.ceil(this.scenes.length / PAGE), 1);
    words(this.current?.name ?? 'Threshold', 32, 42, 38, '#ecebf3', WIDTH - 64); words(this.note, 32, 88, 25, '#a19db2', WIDTH - 64);
    this.scenes.slice(this.page * PAGE, (this.page + 1) * PAGE).forEach((s, i) => button(24, TOP + i * ROW, WIDTH - 48, ROW - 10, `open:${this.page * PAGE + i}`, s.name, s === this.current, 'left'));
    const d = HEIGHT - 212; words(`Detail ${this.detail}`, 36, d + 41, 30, '#a19db2', 300); button(356, d, 120, 82, 'coarser', '−'); button(492, d, 120, 82, 'finer', '+'); button(628, d, 248, 82, 'auto', 'Auto', this.isAuto);
    const y = HEIGHT - 116, w = 162; button(24, y, 90, 92, 'earlier', '‹'); words(`${this.page + 1} / ${pages}`, 178, y + 46, 28, '#a19db2', 110, 'center'); button(242, y, 90, 92, 'later', '›'); button(356, y, w, 92, 'reset', 'Reset'); button(356 + w + 16, y, w, 92, 'hide', 'Hide'); button(356 + 2 * w + 32, y, w, 92, 'exit', 'Exit');
    if (this.pointer) { pen.beginPath(); pen.arc(this.pointer[0], this.pointer[1], 9, 0, 7); pen.fillStyle = '#fff'; pen.fill(); }
  }
  /// Sends the picture to the graphics device, once for both eyes.
  refresh(pointer) {
    const { gl } = this; if (!this.isShown) return; this.point(pointer); if (pointer || this.pointer) { this.pointer = pointer; this.isStale = true; } if (!this.isStale) return;
    this.paint(); gl.bindTexture(gl.TEXTURE_2D, this.texture); gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, this.canvas); gl.bindTexture(gl.TEXTURE_2D, null);
  }
  /// Draws it over an eye's finished picture. The eye's viewport is still set.
  draw(projection, view) {
    if (!this.isShown || !this.middle) return; const { gl } = this; gl.useProgram(this.program); gl.bindVertexArray(this.empty); gl.activeTexture(gl.TEXTURE0); gl.bindTexture(gl.TEXTURE_2D, this.texture);
    gl.enable(gl.DEPTH_TEST); gl.depthFunc(gl.ALWAYS); gl.enable(gl.BLEND); gl.blendFunc(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA); gl.uniformMatrix4fv(this.at.projection, false, projection); gl.uniformMatrix4fv(this.at.view, false, view);
    gl.uniform3fv(this.at.middle, this.middle); gl.uniform3fv(this.at.across, scaled(this.right, WIDE)); gl.uniform3fv(this.at.upwards, scaled(this.up, HIGH)); gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4); gl.disable(gl.BLEND); gl.disable(gl.DEPTH_TEST);
  }
}
