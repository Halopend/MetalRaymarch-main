// What part of a headset's pixels can be drawn in time. It counts late frames and never takes an average, so one
// long frame, such as while a shader is made, costs no sharpness. What was too much is remembered, and tried again after a while.
const COUNT = 24, LATE = 1.5, WAIT = 5000, LONGEST = 40000;

export class Steady {
  constructor(start = 0.5, least = 0.3, period = 1000 / 90) { this.scale = start; this.least = least; this.wanted = this.period = period; this.last = 0; this.rest(); }
  /// A new scene: nothing is known of it yet.
  rest() { this.took = []; this.held = this.failed = null; this.wait = WAIT; this.skip = COUNT; }
  frame(now) {
    const took = now - this.last; this.last = now; if (!(took > 0) || took === now) return; if (this.skip > 0) { this.skip--; return; }
    if (this.took.push(took) < COUNT) return;
    const sorted = this.took.sort((a, b) => a - b), middle = sorted[COUNT >> 1]; this.took = [];
    if (this.period > this.wanted && middle < 0.75 * this.period) { this.period = this.wanted; this.failed = null; }   // the faster rate is there again
    const late = sorted.filter((t) => t > LATE * this.period).length;
    if (late >= COUNT / 4) this.lower(middle, now); else if (late <= COUNT / 12) this.raise(now);
  }
  lower(middle, now) {
    // Fewer pixels than this do not help, or are not worth looking at: then the picture is sharp at the rate there is.
    if (this.scale <= this.least) { if (middle > LATE * this.period) { this.period = middle; this.failed = this.held = null; } return; }
    if (this.failed && this.scale >= this.failed * 0.99) this.wait = Math.min(2 * this.wait, LONGEST);   // it was tried again, and is still too much
    this.failed = this.scale; this.until = now + this.wait; if (this.held >= this.scale) this.held = null;
    this.scale = Math.max(this.least, this.held ?? this.scale * (middle > 2.5 * this.period ? 0.7 : 0.85)); this.skip = 4;
  }
  raise(now) {
    this.held = this.scale; const isTried = this.failed && now < this.until, most = isTried ? 0.97 * this.failed : 1; if (this.scale >= most - 0.01) return;
    const by = this.failed ? (isTried ? (most - this.scale) / 2 : 0.03) : 0.1; this.scale = Math.min(most, this.scale + Math.max(by, 0.01)); this.skip = 4;
  }
}
