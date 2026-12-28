// How a scene is turned, moved and resized. The scene itself stays where its file puts it, so its shader never
// changes: the wearer, or the camera, goes around it the other way.
import { add, combined, normalized, scaled, turned, turnOf, undone } from './scene-file.js?v=';

export class Motion {
  constructor() { this.reset([0, 0, 0]); }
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
  place(p) { return add(this.middle, scaled(turned(undone(this.turn), add(add(p, scaled(this.shift, -1)), scaled(this.middle, -1))), 1 / this.scale)); }
  direction(d) { return turned(undone(this.turn), d); }
  /// A view for the renderer, from an eye's place and directions in the viewer's own space.
  view(eye, right, up, forward, window, viewer = eye) {
    return { eye: this.place(eye), viewer: this.place(viewer), right: this.direction(right), up: this.direction(up), forward: this.direction(forward), window, metre: 1 / this.scale };
  }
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
