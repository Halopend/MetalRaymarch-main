// How a scene is turned, moved and resized. The scene itself stays where its file puts it, so its shader never
// changes: the wearer, or the camera, goes around it the other way.
import { add, combined, normalized, scaled, turned, turnOf, undone } from './scene-file.js?v=';

export class Motion {
  constructor() { this.lead = null; this.reset([0, 0, 0]); }
  /// - Parameter middle: the scene's own middle, which turns and zooms go around.
  reset(middle = this.middle) { this.middle = middle; this.turn = [0, 0, 0, 1]; this.scale = 1; this.shift = [0, 0, 0]; }
  /// Turns by an angle in radians around an axis as the viewer sees it.
  rotate(angle, axis) { this.turn = normalized(combined(turnOf(angle, axis), this.turn)); }
  zoom(by) { this.scale = Math.min(Math.max(this.scale * by, 0.02), 200); }
  /// Resizes around a place the viewer holds, which may move: what was seen at `from` is seen at `to` afterwards. (The app's GrabZoomMapping)
  zoomAbout(by, from, to = from) {
    const scale = Math.min(Math.max(this.scale * by, 0.02), 200), held = add(add(from, scaled(this.middle, -1)), scaled(this.shift, -1));
    this.shift = add(add(to, scaled(this.middle, -1)), scaled(held, -scale / this.scale)); this.scale = scale;
  }
  /// From where the viewer is to the same place in the scene.
  place(p) { const at = add(this.middle, scaled(turned(undone(this.turn), add(add(p, scaled(this.shift, -1)), scaled(this.middle, -1))), 1 / this.scale)); return this.lead ? this.lead.rows.map((r) => r[0] * at[0] + r[1] * at[1] + r[2] * at[2] + r[3]) : at; }
  direction(d) { const to = turned(undone(this.turn), d); return this.lead ? this.lead.rows.map((r) => r[0] * to[0] + r[1] * to[1] + r[2] * to[2]) : to; }
  /// A view for the renderer, from an eye's place and directions in the viewer's own space.
  view(eye, right, up, forward, window, viewer = eye) {
    return { eye: this.place(eye), viewer: this.place(viewer), right: this.direction(right), up: this.direction(up), forward: this.direction(forward), window, metre: (this.lead?.size ?? 1) / this.scale };
  }
}

/// What an animation does to the view, for Motion's `lead`. Its shader stands the scene where `drawn` says, three rows from the room to the scene;
/// the animation wants it where `wanted` says. The view is moved by the difference, so that what is seen is the scene where it is wanted.
export function leading(drawn, wanted) {
  const [a, b, c] = drawn, det = a[0] * (b[1] * c[2] - b[2] * c[1]) - a[1] * (b[0] * c[2] - b[2] * c[0]) + a[2] * (b[0] * c[1] - b[1] * c[0]); if (!(Math.abs(det) > 1e-12)) return null;
  const back = [[b[1] * c[2] - b[2] * c[1], a[2] * c[1] - a[1] * c[2], a[1] * b[2] - a[2] * b[1]], [b[2] * c[0] - b[0] * c[2], a[0] * c[2] - a[2] * c[0], a[2] * b[0] - a[0] * b[2]], [b[0] * c[1] - b[1] * c[0], a[1] * c[0] - a[0] * c[1], a[0] * b[1] - a[1] * b[0]]].map((r) => r.map((x) => x / det));
  const rows = back.map((r) => [0, 1, 2, 3].map((k) => r[0] * (wanted[0][k] - (k === 3 ? a[3] : 0)) + r[1] * (wanted[1][k] - (k === 3 ? b[3] : 0)) + r[2] * (wanted[2][k] - (k === 3 ? c[3] : 0))));
  const [x, y, z] = rows; return { rows, size: Math.cbrt(Math.abs(x[0] * (y[1] * z[2] - y[2] * z[1]) - x[1] * (y[0] * z[2] - y[2] * z[0]) + x[2] * (y[0] * z[1] - y[1] * z[0]))) };
}

/// How large a picture can be drawn in time: smaller at once when frames come late, larger slowly.
export class Pace {
  constructor(start = 0.5, least = 0.2, period = 1000 / 60) { this.scale = start; this.least = least; this.period = period; this.rest(); }
  rest() { this.last = 0; this.frames = 0; this.mean = this.period; }
  frame(now) {
    const took = now - this.last; this.last = now; if (!(took > 0 && took < 1000) || took === now) return;
    this.mean += (took - this.mean) * 0.1; if (++this.frames < 20) return;
    if (this.mean > 1.2 * this.period) this.scale = Math.max(this.least, this.scale * Math.max(0.6, Math.sqrt(this.period / this.mean))); else if (this.mean < 1.08 * this.period && this.scale < 1) this.scale = Math.min(1, this.scale + 0.04); else { this.frames = 0; return; }
    this.frames = 0; this.mean = this.period;
  }
}
