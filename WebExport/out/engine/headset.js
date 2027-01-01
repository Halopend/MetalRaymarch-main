// The engine in a headset. The page loads this file only where the browser can show WebGPU in VR.
//
// The session, the hands and the menu are the viewer's (../vr/xr.js), and so are the headset's layer and the last step onto it
// (../vr/webgpu/renderer.js). Only the picture of each eye comes from this engine.
import { Headset } from '../vr/xr.js?v=';
import { Renderer } from '../vr/webgpu/renderer.js?v=';
import { Steady } from '../vr/fragments/steady.js?v=';

class Worn extends Renderer {
  constructor(engine) {
    super(engine.device, engine.context, engine.format); this.engine = engine;
    engine.device.addEventListener('uncapturederror', (e) => this.problems.add(`WebGPU: ${e.error.message.split('\n')[0].slice(0, 200)}`));
  }
  get name() { return 'WebGPU engine'; }
  /// How a headset's Detail is chosen.
  pace(period) { return new Steady(0.5, 0.3, period); }
  /// Room for a picture of each eye.
  fit(width, height) {
    this.engine.fit(width, height); if (this.eyes && this.width === this.engine.width && this.height === this.engine.height) return;
    this.width = this.engine.width; this.height = this.engine.height; this.old.push(...(this.eyes ?? []).map((e) => e.texture));
    this.eyes = [0, 1].map(() => { const texture = this.engine.picture(); return { texture, view: texture.createView(), format: 'rgba8unorm-srgb' }; });   // read as colours are, with the pixels between
  }
  /// One eye. The engine sends its work at once, into a picture of its own for each eye. What goes onto the headset's picture is only recorded
  /// here, and sent when the frame ends: both eyes change in one step. Before, the right eye was still empty while the left one was done.
  draw(ready, view, [width, height], target, { time, steps }) {
    this.fit(width, height); const picture = this.eyes[this.turn = this.turn ? 0 : 1];
    const { scene } = ready, parameters = [...scene.parameters]; for (const h of scene.held) h.indices.forEach((index, k) => { parameters[index] = h.values[k]; });   // what the fingers moved
    this.engine.draw({ ...ready, scene: { ...scene, parameters } }, view, [width, height], { time, steps, isAdaptive: true, into: picture.view });
    this.last = { picture, width, height }; this.commands((encoder) => this.put(encoder, target));
  }
}

/// - Parameter page: what xr.js asks of a page, without its renderer.
export function headsetFor(engine, page) { return new Headset(Object.defineProperty(page, 'renderer', { value: new Worn(engine) })); }
