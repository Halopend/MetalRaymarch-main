// The menu inside a headset, where the page cannot be seen: a picture of a canvas on a rectangle in the room.
import { add, cross, dot, scaled } from './scene-file.js?v=';

const WIDTH = 900, HEIGHT = 816, WIDE = 0.75, HIGH = WIDE * HEIGHT / WIDTH, ROW = 78, TOP = 118, PAGE = 6;
export class Panel {
  /// - Parameter act: called with 'open' and a scene, or 'reset', 'hide', 'exit', 'finer', 'coarser' and 'auto'.
  /// - Parameter sheet: the renderer's part in it, { load(canvas), show(target, projection, view, middle, across, upwards) }.
  constructor(sheet, act) {
    this.sheet = sheet; this.act = act; this.canvas = Object.assign(document.createElement('canvas'), { width: WIDTH, height: HEIGHT }); this.pen = this.canvas.getContext('2d');
    this.scenes = []; this.current = null; this.note = ''; this.detail = ''; this.isAuto = true; this.page = 0; this.isShown = true; this.hover = null; this.buttons = []; this.pointer = null; this.isStale = true;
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
    if (!this.isShown) return; this.point(pointer); if (pointer || this.pointer) { this.pointer = pointer; this.isStale = true; } if (!this.isStale) return;
    this.paint(); this.sheet.load(this.canvas);
  }
  /// Draws it over an eye's finished picture.
  draw(target, projection, view) { if (this.isShown && this.middle) this.sheet.show(target, projection, view, this.middle, scaled(this.right, WIDE), scaled(this.up, HIGH)); }
}
