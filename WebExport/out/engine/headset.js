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
  fit(width, height) { this.engine.fit(width, height); this.width = this.engine.width; this.height = this.engine.height; }
  /// One eye. The engine sends its own work at once and has one place for a picture, so what was recorded before goes out first, in order.
  draw(ready, view, [width, height], target, { time, steps }) {
    if (this.frame) { this.send(this.frame); this.frame = this.device.createCommandEncoder(); }
    const { scene } = ready, parameters = [...scene.parameters]; for (const h of scene.held) h.indices.forEach((index, k) => { parameters[index] = h.values[k]; });   // what the fingers moved
    this.engine.draw({ ...ready, scene: { ...scene, parameters } }, view, [width, height], { time, steps, isAdaptive: true, isShown: false });
    this.fit(width, height); this.last = { picture: this.picture(ready.filter ? this.engine.filtered : this.engine.smooth), width, height }; this.commands((encoder) => this.put(encoder, target));
  }
  /// An engine's texture as the last step reads one.
  picture(texture) { if (!this.pictures?.has(texture)) (this.pictures ??= new WeakMap()).set(texture, { texture, view: texture.createView(), format: 'rgba8unorm-srgb' }); return this.pictures.get(texture); }
}

/// - Parameter page: what xr.js asks of a page, without its renderer.
export function headsetFor(engine, page) { return new Headset(Object.defineProperty(page, 'renderer', { value: new Worn(engine) })); }
