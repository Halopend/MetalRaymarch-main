// Threshold's engine for WebGPU: a module that draws a scene with compute stages. It knows nothing of a page's controls.
//
//   const engine = await Engine.open(canvas);
//   const ready = await engine.prepare(scene);          // a scene as vr/scene-file.js reads it
//   engine.draw(ready, view, [width, height]);          // a view as vr/motion.js gives it
//
// Each stage writes down what the next one needs (stages.js says which there are). What has not changed since the last
// picture is kept: while the view and the shape stand still only the look runs, however slow the scene is to march.
import { length, scaled, turned } from '../vr/scene-file.js?v=';
import { translate } from '../vr/webgpu/wgsl.js?v=';
import { VIEW_BYTES, bounded, lookOf, shapeOf, spread } from './stages.js?v=';

const BLOCKS = [16, 4], GROUP = 8, LOOK_BYTES = 8 * 16 + 16 + 30 * 4 + 8;
const SHOW = `
struct Shown { part: vec2f, whole: vec2f }
@group(0) @binding(0) var<uniform> shown: Shown;
@group(0) @binding(1) var picture: texture_2d<f32>;
@group(0) @binding(2) var reading: sampler;
struct Corner { @builtin(position) at: vec4f, @location(0) across: vec2f }
@vertex fn corners(@builtin(vertex_index) i: u32) -> Corner { let p = vec2f(f32(i32(i == 1u) * 4 - 1), f32(i32(i == 2u) * 4 - 1)); return Corner(vec4f(p, 0, 1), p * 0.5 + 0.5); }
@fragment fn main(@location(0) across: vec2f) -> @location(0) vec4f {
  let c = textureSampleLevel(picture, reading, clamp(across * shown.part, vec2f(0.5), shown.part - 0.5) / shown.whole, 0).rgb;
  return vec4f(select(1.055 * pow(max(c, vec3f(1e-6)), vec3f(1.0 / 2.4)) - 0.055, 12.92 * c, c <= vec3f(0.0031308)), 1);
}`;
const CORNERS = '\n@vertex fn corners(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f { return vec4f(f32(i32(i == 1u) * 4 - 1), f32(i32(i == 2u) * 4 - 1), 0, 1); }';
/// Lays a picture over the ones before it, as their average.
const GATHER = `
@group(0) @binding(0) var picture: texture_2d<f32>;
@fragment fn main(@builtin(position) at: vec4f) -> @location(0) vec4f { return vec4f(textureLoad(picture, vec2u(at.xy), 0).rgb, 1); }${CORNERS}`;
/// How many pictures of a view that stands still are averaged, each with its rays at another place in their pixels.
export const SAMPLES = 16;
const halton = (k, base) => { let x = 0, part = 1; for (; k; k = Math.floor(k / base)) { part /= base; x += part * (k % base); } return x; };
/// What each stage reads and writes, by the numbers in stages.js.
const STAGES = { clear: [0, 3, 4, 5], march: [0, 1, 3], nearby: [0, 1, 2], look: [0, 1, 2, 3, 4] };

export class Engine {
  static async open(canvas) {
    if (!navigator.gpu) throw new Error('This browser has no WebGPU, which this page draws with.');
    const adapter = await navigator.gpu.requestAdapter({ powerPreference: 'high-performance' }); if (!adapter) throw new Error('This device gives the page no WebGPU.');
    const { maxStorageBufferBindingSize, maxBufferSize } = adapter.limits, canTime = adapter.features.has('timestamp-query');
    const device = await adapter.requestDevice({ requiredLimits: { maxStorageBufferBindingSize, maxBufferSize }, requiredFeatures: canTime ? ['timestamp-query'] : [] });
    const context = canvas.getContext('webgpu'), format = navigator.gpu.getPreferredCanvasFormat(); if (!context) throw new Error('The picture cannot be drawn with WebGPU here.');
    context.configure({ device, format, alphaMode: 'opaque' }); return new Engine(device, context, format, canTime);
  }

  constructor(device, context, format, canTime) {
    Object.assign(this, { device, context, format, modules: new Map(), width: 0, height: 0, kept: {}, stages: [], times: null, problem: null });
    device.lost.then((why) => { if (why.reason !== 'destroyed') this.lost?.(); }); device.addEventListener('uncapturederror', (e) => { console.error(e.error); this.problem = e.error.message; });
    const uniform = (size) => device.createBuffer({ size: Math.ceil(size / 16) * 16, usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST });
    this.view = uniform(VIEW_BYTES); this.looks = uniform(LOOK_BYTES); this.shown = uniform(16); this.filtering = uniform(16);
    this.blocks = BLOCKS.map((block, k) => { const b = uniform(16); device.queue.writeBuffer(b, 0, new Float32Array([block, k ? BLOCKS[k - 1] : 0])); return b; });
    this.numbers = [uniform(1024), uniform(4096)];   // the formula's, and those of its surface and atmospheres
    this.sampler = device.createSampler({ magFilter: 'linear', minFilter: 'linear' });
    const entry = (binding, kind) => ({ binding, visibility: GPUShaderStage.COMPUTE, ...kind }), isUniform = { buffer: { type: 'uniform' } }, number = { texture: { sampleType: 'unfilterable-float' } };
    const kinds = { clear: [isUniform, number, { storageTexture: { format: 'rg32float' } }, isUniform], march: [isUniform, { buffer: { type: 'storage' } }, number], nearby: [isUniform, { buffer: { type: 'storage' } }, { buffer: { type: 'storage' } }], look: [isUniform, { buffer: { type: 'read-only-storage' } }, { buffer: { type: 'read-only-storage' } }, { storageTexture: { format: 'rgba16float' } }, isUniform] };
    this.own = device.createBindGroupLayout({ entries: [entry(0, isUniform)] });
    this.layouts = Object.fromEntries(Object.entries(STAGES).map(([name, at]) => [name, device.createBindGroupLayout({ entries: at.map((binding, k) => entry(binding, kinds[name][k])) })]));
    this.values = this.numbers.map((buffer) => device.createBindGroup({ layout: this.own, entries: [{ binding: 0, resource: { buffer } }] }));
    const module = device.createShaderModule({ code: SHOW }); this.show = device.createRenderPipeline({ layout: 'auto', vertex: { module }, fragment: { module, targets: [{ format }] } });
    const over = { srcFactor: 'constant', dstFactor: 'one-minus-constant' }, gathers = device.createShaderModule({ code: GATHER }); this.gather = device.createRenderPipeline({ layout: 'auto', vertex: { module: gathers }, fragment: { module: gathers, targets: [{ format: 'rgba16float', blend: { color: over, alpha: over } }] } });
    if (canTime) { this.queries = device.createQuerySet({ type: 'timestamp', count: 16 }); this.answers = device.createBuffer({ size: 128, usage: GPUBufferUsage.QUERY_RESOLVE | GPUBufferUsage.COPY_SRC }); this.read = device.createBuffer({ size: 128, usage: GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ }); }
  }

  /// The programs of a scene. What was made for the same text before is used again, so that moving a slider makes nothing.
  async prepare(scene) {
    const shape = shapeOf(scene), look = lookOf(scene);
    const [shaped, looked, filter] = await Promise.all([this.made(shape, shape.clears ? ['clear', 'march', 'nearby'] : ['march', 'nearby']), this.made(look, ['look']), look.filter ? this.filterOf(look.filter) : null]);
    return { scene, shape: shaped, look: looked, filter, clears: shape.clears };
  }
  made({ glsl, wgsl }, entries) {
    const key = `${entries} ${glsl} ${wgsl}`; let made = this.modules.get(key); if (made) { this.modules.delete(key); this.modules.set(key, made); return made; }
    made = (async () => {
      const { device } = this, library = await translate(glsl), module = device.createShaderModule({ code: `${bounded(library.code)}\n${wgsl}` });
      try {
        const pipelines = await Promise.all(entries.map((entryPoint) => device.createComputePipelineAsync({ layout: device.createPipelineLayout({ bindGroupLayouts: [this.own, this.layouts[entryPoint]] }), compute: { module, entryPoint } })));
        return { fields: library.fields, ...Object.fromEntries(entries.map((name, k) => [name, pipelines[k]])) };
      } catch (problem) { const said = (await module.getCompilationInfo()).messages.filter((m) => m.type === 'error').map((m) => `${m.lineNum}: ${m.message}`).join('\n'); throw new Error(`The scene's shader does not compile: ${(said || problem.message).slice(0, 600)}`); }
    })();
    made.catch(() => this.modules.delete(key)); this.modules.set(key, made); if (this.modules.size > 24) this.modules.delete(this.modules.keys().next().value); return made;
  }
  async filterOf(glsl) {
    const found = this.modules.get(glsl); if (found) return found;
    const made = (async () => {
      const { device } = this, { code, fields } = await translate(glsl.replaceAll('texture(picture, clamp(p, vec2(0.5), size - 0.5) / whole)', 'textureLod(picture, clamp(p, vec2(0.5), size - 0.5) / whole, 0.0)')), module = device.createShaderModule({ code: code + CORNERS });
      const entries = [{ binding: 0, buffer: {} }, { binding: 1, texture: {} }, { binding: 2, sampler: {} }].map((e) => ({ ...e, visibility: GPUShaderStage.FRAGMENT })), layout = this.filterLayout ??= device.createBindGroupLayout({ entries });
      return { fields, pipeline: await device.createRenderPipelineAsync({ layout: device.createPipelineLayout({ bindGroupLayouts: [layout] }), vertex: { module, entryPoint: 'corners' }, fragment: { module, entryPoint: 'main', targets: [{ format: 'rgba16float' }] } }) };
    })();
    made.catch(() => this.modules.delete(glsl)); this.modules.set(glsl, made); return made;
  }

  /// Makes room for a picture of exactly this size.
  fit(width, height) {
    if (width === this.width && height === this.height) return; const { device } = this; this.width = width; this.height = height; this.kept = {};
    for (const old of [this.landings, this.around, ...(this.clear ?? []), this.drawn, this.smooth, this.filtered]) old?.destroy();
    const buffer = (bytes) => device.createBuffer({ size: width * height * bytes, usage: GPUBufferUsage.STORAGE }), texture = (format, w, h, usage) => device.createTexture({ format, size: [w, h], usage: GPUTextureUsage.TEXTURE_BINDING | usage });
    this.landings = buffer(16); this.around = buffer(32); this.clear = BLOCKS.map((b) => texture('rg32float', Math.ceil(width / b), Math.ceil(height / b), GPUTextureUsage.STORAGE_BINDING));
    this.drawn = texture('rgba16float', width, height, GPUTextureUsage.STORAGE_BINDING); this.smooth = texture('rgba16float', width, height, GPUTextureUsage.RENDER_ATTACHMENT); this.filtered = texture('rgba16float', width, height, GPUTextureUsage.RENDER_ATTACHMENT);
    const group = (name, resources) => device.createBindGroup({ layout: this.layouts[name], entries: STAGES[name].map((binding, k) => ({ binding, resource: resources[k] })) }), b = (buffer) => ({ buffer }), view = b(this.view), [far, near] = this.clear.map((t) => t.createView());
    const nothing = this.nothing ??= texture('rg32float', 1, 1, 0).createView();
    this.groups = { clear: [group('clear', [view, nothing, far, b(this.blocks[0])]), group('clear', [view, far, near, b(this.blocks[1])])], march: group('march', [view, b(this.landings), near]), nearby: group('nearby', [view, b(this.landings), b(this.around)]), look: group('look', [view, b(this.landings), b(this.around), this.drawn.createView(), b(this.looks)]) };
    const showing = (picture) => device.createBindGroup({ layout: this.show.getBindGroupLayout(0), entries: [{ binding: 0, resource: b(this.shown) }, { binding: 1, resource: picture.createView() }, { binding: 2, resource: this.sampler }] });
    this.gathering = device.createBindGroup({ layout: this.gather.getBindGroupLayout(0), entries: [{ binding: 0, resource: this.drawn.createView() }] }); this.showing = [showing(this.smooth), showing(this.filtered)]; this.filterGroup = null; device.queue.writeBuffer(this.shown, 0, new Float32Array([width, height, width, height]));
  }

  /// Draws a scene and shows it on the canvas.
  /// - Parameter view: { eye, right, up, forward, window, viewer, metre }, as vr/motion.js gives it.
  /// - Parameter sample: 0 begins a picture. 1, 2 and on, up to SAMPLES, each add to it, which smooths its edges: for a view, a scene and a time that stand still.
  /// - Returns: the names of the stages that ran. The others had nothing new to do.
  draw(ready, view, [width, height], { time = 0, steps = 1000, sample = 0 } = {}) {
    const { device, kept } = this, { scene } = ready, v = scene.palette, turn = (x) => x - Math.trunc(x); this.fit(width, height);
    const c = scene.clearing, m = view.metre, radius = c ? c.radius * m : 0, fade = c ? Math.max(c.fade * m, 1e-4) : 0, reach = radius * (c?.squareness > 0 ? Math.sqrt(3) : 1) + 2 * fade;
    const light = scene.surface?.file.sun ? turned(scene.rotation, scene.surface.file.sun) : v.sun, strong = length(light) || 1, [left, low, wide, high] = view.window, window = sample ? [left + (halton(sample, 2) - 0.5) * wide / width, low + (halton(sample, 3) - 0.5) * high / height, wide, high] : view.window;
    const shape = [...view.eye, 0, ...view.right, 0, ...view.up, 0, ...view.forward, 0, ...window, ...view.viewer, 0, radius, c?.squareness ?? 0, fade, c?.strength ?? 0], lights = [...scaled(light, 1 / strong), strong, ...v.spot, 0];
    const rest = [width, height, scene.far * Math.max(m, 1), reach * reach], counts = [steps, scene.hitSize, scene.countedSteps, scene.nearnessFade, scene.size, scene.nearnessClear, 0];
    device.queue.writeBuffer(this.view, 0, new Float32Array([...shape, ...lights, ...rest, time, ...counts]));
    const knobs = this.fill(0, ready.shape.fields, spread('knob', scene.parameters)), air = scene.atmospheres.map((a, k) => spread(`air${'abcdefgh'[k]}`, a.values));
    this.fill(1, ready.look.fields, Object.assign({}, scene.surface ? spread('skin', scene.surface.values) : {}, ...air));
    const hue = turn(v.hueSpeed * time) * 2 * Math.PI, pulse = v.pulseAmount > 0 ? 1 + 0.5 * v.pulseAmount * Math.sin(2 * Math.PI * v.pulseRate * time) : 1, stops = Array.from({ length: 8 }, (_, k) => v.stops[k] ?? [0, 0, 0, 1]).flat();
    device.queue.writeBuffer(this.looks, 0, new Float32Array([...stops, ...v.bloom, 0, Math.cos(hue), Math.sin(hue), ...(view.lean ?? [0, 0]), window[2] / 2, window[3] / 2, v.stops.length, v.mapping, v.loops ? 1 : 0, v.smoothing, v.mix, v.repeats, turn(v.offset + v.cycling * time), v.corners,
      v.sunStrength, 0.25 * v.spotStrength, Math.min(Math.max(v.spotWarmth, -1), 1), v.shininess, v.hueAmount, v.saturation * pulse, v.contrast, v.bloomStrength, v.bloomPassing, v.highlights, v.vibrance, v.shadows, v.curve, v.vignette, v.tonemap, v.gamma]));

    const marched = `${shape} ${rest} ${counts} ${knobs}`, isMarched = kept.shape === ready.shape && kept.marched === marched, isNear = isMarched && kept.lights === `${lights}`;
    Object.assign(kept, { shape: ready.shape, marched, lights: `${lights}` });
    const encoder = device.createCommandEncoder(), ran = this.stages = [], spread8 = (n) => Math.ceil(n / GROUP), timed = this.isTiming && this.queries && !this.isReading;
    const stamps = () => { const k = 2 * ran.length; return timed ? { timestampWrites: { querySet: this.queries, beginningOfPassWriteIndex: k, endOfPassWriteIndex: k + 1 } } : {}; };
    const compute = (name, pipeline, values, groups, w, h) => { const pass = encoder.beginComputePass(stamps()); ran.push(name); pass.setPipeline(pipeline); pass.setBindGroup(0, values); for (const [k, group] of [groups].flat().entries()) { pass.setBindGroup(1, group); pass.dispatchWorkgroups(spread8(w[k] ?? w), spread8(h[k] ?? h)); } pass.end(); };
    if (!isMarched && ready.clears) compute('clear', ready.shape.clear, this.values[0], this.groups.clear, BLOCKS.map((b) => Math.ceil(width / b)), BLOCKS.map((b) => Math.ceil(height / b)));
    if (!isMarched) compute('march', ready.shape.march, this.values[0], this.groups.march, width, height);
    if (!isNear) compute('nearby', ready.shape.nearby, this.values[0], this.groups.nearby, width, height);
    compute('look', ready.look.look, this.values[1], this.groups.look, width, height);
    const render = (name, view, pipeline, group, share = 1) => { const pass = encoder.beginRenderPass({ colorAttachments: [{ view, loadOp: share < 1 ? 'load' : 'clear', storeOp: 'store' }], ...stamps() }); ran.push(name); pass.setBlendConstant([share, share, share, share]); pass.setPipeline(pipeline); pass.setBindGroup(0, group); pass.draw(3); pass.end(); };
    render('gather', this.smooth.createView(), this.gather, this.gathering, 1 / (sample + 1));
    if (ready.filter) {
      const { fields, pipeline } = ready.filter, data = new Float32Array(4); data.set([width, height], fields.size.offset / 4); if (fields.whole) data.set([width, height], fields.whole.offset / 4); device.queue.writeBuffer(this.filtering, 0, data);
      this.filterGroup ??= device.createBindGroup({ layout: this.filterLayout, entries: [{ binding: 0, resource: { buffer: this.filtering } }, { binding: 1, resource: this.smooth.createView() }, { binding: 2, resource: this.sampler }] }); render('filter', this.filtered.createView(), pipeline, this.filterGroup);
    }
    render('show', this.context.getCurrentTexture().createView(), this.show, this.showing[ready.filter ? 1 : 0]);
    if (timed) { encoder.resolveQuerySet(this.queries, 0, 2 * ran.length, this.answers, 0); encoder.copyBufferToBuffer(this.answers, 0, this.read, 0, 128); }
    device.queue.submit([encoder.finish()]); if (timed) this.note([...ran]); return ran;
  }
  /// Writes a scene's own numbers where its programs read them. - Returns: them, to tell whether they changed.
  fill(which, fields, values) {
    const data = new Float32Array((which ? 4096 : 1024) / 4); for (const [name, four] of Object.entries(values)) if (fields[name]) data.set(four, fields[name].offset / 4);
    this.device.queue.writeBuffer(this.numbers[which], 0, data); return which ? '' : data.slice(0, 16).join();
  }
  /// How long each stage took on the graphics device, in `times`, by name. Only while `isTiming`. A drawing pass may begin before the one before it has ended, and is counted from that end.
  async note(ran) {
    this.isReading = true;
    try { await this.read.mapAsync(GPUMapMode.READ); const at = new BigUint64Array(this.read.getMappedRange()); this.times = Object.fromEntries(ran.map((name, k) => [name, Number(at[2 * k + 1] - (k && at[2 * k - 1] > at[2 * k] ? at[2 * k - 1] : at[2 * k])) / 1e6])); this.read.unmap(); } catch { this.times = null; }
    this.isReading = false;
  }
  /// Forgets what was kept, so that the next picture runs every stage. For timing.
  forget() { this.kept = {}; }
  /// Waits until what was drawn is really drawn, to time it.
  settle() { return this.device.queue.onSubmittedWorkDone(); }
}
