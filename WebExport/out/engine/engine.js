// Threshold's engine for WebGPU: a module that draws a scene with compute stages. It knows nothing of a page's controls.
//
//   const engine = await Engine.open(canvas);
//   const ready = await engine.prepare(scene);          // a scene as vr/scene-file.js reads it
//   engine.draw(ready, view, [width, height]);          // a view as vr/motion.js gives it
//
// Each stage writes down what the next one needs (stages.js says which there are). What has not changed since the last
// picture is kept: while the view and the shape stand still only the look runs, however slow the scene is to march.
import { lookNumbers, named } from '../vr/look.js?v=';
import { length, scaled, turned } from '../vr/scene-file.js?v=';
import { translate } from '../vr/webgpu/wgsl.js?v=';
import { VIEW_BYTES, lookOf, shapeOf, spread } from './stages.js?v=';

const BLOCKS = [16, 4], GROUP = 8, ROOM = 256;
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
/// Every second pixel each way is drawn first. Where the four around a gap agree, the gap is filled from them. The others go on a list,
/// in blocks of eight by eight so that neighbours stay together, and the graphics device then starts as much work as the list is long.
/// The law is the app's Adaptive Sampling, as on vr/fragments/: what is thinner than two pixels can lie between four that agree.
const BETWEEN = `
struct List { count: atomic<u32>, at: array<u32> }
@group(0) @binding(0) var<uniform> shown: vec4f;   // the picture's size, and how far apart colours may be
@group(0) @binding(1) var some: texture_2d<f32>;
@group(0) @binding(2) var drawn: texture_storage_2d<rgba16float, write>;
@group(0) @binding(3) var<storage, read_write> list: List;
@group(0) @binding(4) var<storage, read_write> work: array<u32, 3>;
var<workgroup> marked: array<u32, 64>; var<workgroup> begin: u32;
fn differs(id: vec2u) -> bool {
  let a = id / 2; let b = a + 1; let odd = id & vec2u(1); let c = textureLoad(some, a, 0); if (all(odd == vec2u(0))) { textureStore(drawn, id, c); return false; }
  if (any(vec2f(2 * b) >= shown.xy)) { return true; }
  let r = textureLoad(some, vec2u(b.x, a.y), 0); let u = textureLoad(some, vec2u(a.x, b.y), 0); let d = textureLoad(some, b, 0);
  let apart = sqrt(max(max(c.rgb, r.rgb), max(u.rgb, d.rgb))) - sqrt(min(min(c.rgb, r.rgb), min(u.rgb, d.rgb))); let near = min(min(c.a, r.a), min(u.a, d.a)); let far = max(max(c.a, r.a), max(u.a, d.a));
  if (max(apart.r, max(apart.g, apart.b)) > shown.z || (far > 0 && (near <= 0 || far > 1.05 * near))) { return true; }
  textureStore(drawn, id, select(select(0.25 * (c + r + u + d), 0.5 * (c + u), odd.x == 0), 0.5 * (c + r), odd.y == 0)); return false;
}
@compute @workgroup_size(8, 8) fn between(@builtin(global_invocation_id) id: vec3u, @builtin(local_invocation_index) k: u32) {
  let isMarked = all(vec2f(id.xy) < shown.xy) && differs(id.xy); marked[k] = u32(isMarked); workgroupBarrier();
  var before = 0u; var all = 0u; for (var i = 0u; i < 64; i++) { all += marked[i]; before += select(0u, marked[i], i < k); }
  if (k == 0) { begin = atomicAdd(&list.count, all); } workgroupBarrier();
  if (isMarked) { list.at[begin + before] = id.x | (id.y << 16); }
}
@compute @workgroup_size(1) fn plan() { let groups = (atomicLoad(&list.count) + 63) / 64; work[0] = min(groups, 256); work[1] = (groups + 255) / 256; work[2] = 1; }`;
/// What each stage reads and writes, by the numbers in stages.js.
const STAGES = { clear: [0, 3, 4, 5], march: [0, 1, 3, 6, 7], nearby: [0, 1, 2, 6, 7], look: [0, 1, 2, 3, 6, 7] };
/// Which pixels a stage works on, as stages.js reads it: every second one, every one, or those on the list.
const PARTS = { some: 2, all: 1, rest: 0 };

export class Engine {
  /// - Parameter isWorn: whether its pictures are to be shown in a headset too.
  static async open(canvas, { isWorn = false } = {}) {
    if (!navigator.gpu) throw new Error('This browser has no WebGPU, which this page draws with.');
    const adapter = await navigator.gpu.requestAdapter({ powerPreference: 'high-performance', ...(isWorn ? { xrCompatible: true } : {}) }); if (!adapter) throw new Error('This device gives the page no WebGPU.');
    const { maxStorageBufferBindingSize, maxBufferSize } = adapter.limits, canTime = adapter.features.has('timestamp-query');
    const device = await adapter.requestDevice({ requiredLimits: { maxStorageBufferBindingSize, maxBufferSize }, requiredFeatures: canTime ? ['timestamp-query'] : [] });
    const context = canvas.getContext('webgpu'), format = navigator.gpu.getPreferredCanvasFormat(); if (!context) throw new Error('The picture cannot be drawn with WebGPU here.');
    context.configure({ device, format, alphaMode: 'opaque' }); return new Engine(device, context, format, canTime);
  }

  constructor(device, context, format, canTime) {
    Object.assign(this, { device, context, format, modules: new Map(), width: 0, height: 0, kept: {}, stages: [], times: null, problem: null });
    device.lost.then((why) => { if (why.reason !== 'destroyed') this.lost?.(); }); device.addEventListener('uncapturederror', (e) => { console.error(e.error); this.problem = e.error.message; });
    const uniform = (size) => device.createBuffer({ size: Math.ceil(size / 16) * 16, usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST });
    this.view = uniform(VIEW_BYTES); this.shown = uniform(16); this.filtering = uniform(16);
    this.blocks = BLOCKS.map((block, k) => { const b = uniform(16); device.queue.writeBuffer(b, 0, new Float32Array([block, k ? BLOCKS[k - 1] : 0])); return b; });
    this.numbers = [uniform(1024), uniform(4096)];   // the formula's, and those of its surface and atmospheres
    this.sampler = device.createSampler({ magFilter: 'linear', minFilter: 'linear' });
    const entry = (binding, kind) => ({ binding, visibility: GPUShaderStage.COMPUTE, ...kind }), isUniform = { buffer: { type: 'uniform' } }, isRead = { buffer: { type: 'read-only-storage' } }, number = { texture: { sampleType: 'unfilterable-float' } };
    const kinds = { clear: [isUniform, number, { storageTexture: { format: 'rg32float' } }, isUniform], march: [isUniform, { buffer: { type: 'storage' } }, number, isRead, isUniform], nearby: [isUniform, { buffer: { type: 'storage' } }, { buffer: { type: 'storage' } }, isRead, isUniform], look: [isUniform, isRead, isRead, { storageTexture: { format: 'rgba16float' } }, isRead, isUniform] };
    this.own = device.createBindGroupLayout({ entries: [entry(0, isUniform)] });
    this.layouts = Object.fromEntries(Object.entries(STAGES).map(([name, at]) => [name, device.createBindGroupLayout({ entries: at.map((binding, k) => entry(binding, kinds[name][k])) })]));
    this.values = this.numbers.map((buffer) => device.createBindGroup({ layout: this.own, entries: [{ binding: 0, resource: { buffer } }] }));
    this.parts = Object.fromEntries(Object.entries(PARTS).map(([name, step]) => { const b = uniform(16); device.queue.writeBuffer(b, 0, new Uint32Array([step, 0, 0, 0])); return [name, b]; })); this.sampling = uniform(16);
    this.work = device.createBuffer({ size: 16, usage: GPUBufferUsage.STORAGE | GPUBufferUsage.INDIRECT });
    const betweens = device.createShaderModule({ code: BETWEEN }); this.betweenLayout = device.createBindGroupLayout({ entries: [entry(0, isUniform), entry(1, number), entry(2, { storageTexture: { format: 'rgba16float' } }), entry(3, { buffer: { type: 'storage' } }), entry(4, { buffer: { type: 'storage' } })] });
    [this.between, this.plan] = ['between', 'plan'].map((entryPoint) => device.createComputePipeline({ layout: device.createPipelineLayout({ bindGroupLayouts: [this.betweenLayout] }), compute: { module: betweens, entryPoint } }));
    const module = device.createShaderModule({ code: SHOW }); this.show = device.createRenderPipeline({ layout: 'auto', vertex: { module }, fragment: { module, targets: [{ format }] } });
    const over = { srcFactor: 'constant', dstFactor: 'one-minus-constant' }, gathers = device.createShaderModule({ code: GATHER }); this.gather = device.createRenderPipeline({ layout: 'auto', vertex: { module: gathers }, fragment: { module: gathers, targets: [{ format: 'rgba16float', blend: { color: over, alpha: over } }] } });
    if (canTime) { this.queries = device.createQuerySet({ type: 'timestamp', count: 32 }); this.answers = device.createBuffer({ size: 256, usage: GPUBufferUsage.QUERY_RESOLVE | GPUBufferUsage.COPY_SRC }); this.read = device.createBuffer({ size: 256, usage: GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ }); }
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
      const { device } = this, library = await translate(glsl), module = device.createShaderModule({ code: `${library.code}\n${wgsl}` });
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

  /// Makes room for a picture of at least this size. Room that was made is kept: making it anew at each step of a window or of the resolution was a stutter.
  fit(width, height) {
    if (width <= this.width && height <= this.height) return; const { device } = this; [width, height] = [[width, this.width], [height, this.height]].map(([now, before]) => Math.max(Math.ceil(now / ROOM) * ROOM, before)); this.width = width; this.height = height; this.kept = {};
    for (const old of [this.landings, this.around, ...(this.clear ?? []), this.some, this.list, this.drawn, this.smooth, this.filtered]) old?.destroy();
    const buffer = (bytes) => device.createBuffer({ size: width * height * bytes, usage: GPUBufferUsage.STORAGE }), texture = (format, w, h, usage) => device.createTexture({ format, size: [w, h], usage: GPUTextureUsage.TEXTURE_BINDING | usage });
    this.landings = buffer(16); this.list = device.createBuffer({ size: 4 * (width * height + 1), usage: GPUBufferUsage.STORAGE | GPUBufferUsage.COPY_DST }); this.some = texture('rgba16float', Math.ceil(width / 2), Math.ceil(height / 2), GPUTextureUsage.STORAGE_BINDING); this.around = buffer(32); this.clear = BLOCKS.map((b) => texture('rg32float', Math.ceil(width / b), Math.ceil(height / b), GPUTextureUsage.STORAGE_BINDING));
    this.drawn = texture('rgba16float', width, height, GPUTextureUsage.STORAGE_BINDING); this.smooth = texture('rgba16float', width, height, GPUTextureUsage.RENDER_ATTACHMENT); this.filtered = texture('rgba16float', width, height, GPUTextureUsage.RENDER_ATTACHMENT);
    const group = (name, resources) => device.createBindGroup({ layout: this.layouts[name], entries: STAGES[name].map((binding, k) => ({ binding, resource: resources[k] })) }), b = (buffer) => ({ buffer }), view = b(this.view), [far, near] = this.clear.map((t) => t.createView());
    const nothing = this.nothing ??= texture('rg32float', 1, 1, 0).createView();
    this.groups = { clear: [group('clear', [view, nothing, far, b(this.blocks[0])]), group('clear', [view, far, near, b(this.blocks[1])])], between: device.createBindGroup({ layout: this.betweenLayout, entries: [b(this.sampling), this.some.createView(), this.drawn.createView(), b(this.list), b(this.work)].map((resource, binding) => ({ binding, resource })) }) };
    for (const [name, step] of Object.entries(this.parts)) { const which = [b(this.list), b(step)], into = (name === 'some' ? this.some : this.drawn).createView(); this.groups[name] = { march: group('march', [view, b(this.landings), near, ...which]), nearby: group('nearby', [view, b(this.landings), b(this.around), ...which]), look: group('look', [view, b(this.landings), b(this.around), into, ...which]) }; }
    const showing = (picture) => device.createBindGroup({ layout: this.show.getBindGroupLayout(0), entries: [{ binding: 0, resource: b(this.shown) }, { binding: 1, resource: picture.createView() }, { binding: 2, resource: this.sampler }] });
    this.gathering = device.createBindGroup({ layout: this.gather.getBindGroupLayout(0), entries: [{ binding: 0, resource: this.drawn.createView() }] }); this.showing = [showing(this.smooth), showing(this.filtered)]; this.filterGroup = null;
  }

  /// A picture of the size there is room for, for `draw` to leave one in.
  picture() { return this.device.createTexture({ format: 'rgba16float', size: [this.width, this.height], usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.TEXTURE_BINDING }); }

  /// Draws a scene and shows it on the canvas.
  /// - Parameter view: { eye, right, up, forward, window, viewer, metre }, as vr/motion.js gives it.
  /// - Parameter sample: 0 begins a picture. 1, 2 and on, up to SAMPLES, each add to it, which smooths its edges: for a view, a scene and a time that stand still.
  /// - Parameter isAdaptive: whether only the pixels that need it are followed. Otherwise every one is.
  /// - Parameter into: a place to leave the finished picture in, of the kind `picture()` makes, instead of showing it on the canvas.
  /// `waiting` is how many pictures the graphics device has yet to finish, and `finished` is called with each one's milliseconds and when it was done.
  /// - Returns: the names of the stages that ran. The others had nothing new to do.
  draw(ready, view, [width, height], { time = 0, steps = 1000, sample = 0, isAdaptive = false, into = null } = {}) {
    const { device, kept } = this, { scene } = ready, v = scene.palette, turn = (x) => x - Math.trunc(x); this.fit(width, height); device.queue.writeBuffer(this.shown, 0, new Float32Array([width, height, this.width, this.height]));
    const c = scene.clearing, m = view.metre, radius = c ? c.radius * m : 0, fade = c ? Math.max(c.fade * m, 1e-4) : 0, reach = radius * (c?.squareness > 0 ? Math.sqrt(3) : 1) + 2 * fade;
    const light = scene.surface?.file.sun ? turned(scene.rotation, scene.surface.file.sun) : v.sun, strong = length(light) || 1, [left, low, wide, high] = view.window, window = sample ? [left + (halton(sample, 2) - 0.5) * wide / width, low + (halton(sample, 3) - 0.5) * high / height, wide, high] : view.window;
    const shape = [...view.eye, 0, ...view.right, 0, ...view.up, 0, ...view.forward, 0, ...window, ...view.viewer, 0, radius, c?.squareness ?? 0, fade, c?.strength ?? 0], lights = [...scaled(light, 1 / strong), strong, ...v.spot, 0];
    const rest = [width, height, scene.far * Math.max(m, 1), reach * reach], counts = [steps, scene.hitSize, scene.countedSteps, scene.nearnessFade, scene.size, scene.nearnessClear];
    const knobs = this.fill(0, ready.shape.fields, spread('knob', scene.parameters)), air = scene.atmospheres.map((a, k) => spread(`air${'abcdefgh'[k]}`, a.values));
    const hue = turn(v.hueSpeed * time) * 2 * Math.PI, look = Object.fromEntries(Object.entries(lookNumbers(scene)).map(([name, x]) => [named(name), x]));
    this.fill(1, ready.look.fields, Object.assign(look, { kStops: v.stops.flat(), hue: [Math.cos(hue), Math.sin(hue)], lean: view.lean ?? [0, 0], span: [window[2] / 2, window[3] / 2], turned: turn(v.offset + v.cycling * time) }, scene.surface && spread('skin', scene.surface.values), ...air));
    const marched = `${shape} ${rest} ${counts} ${knobs}`, isMarched = kept.shape === ready.shape && kept.marched === marched, isNear = isMarched && kept.lights === `${lights}`;
    const isWhole = isNear && kept.isWhole;   // whether every pixel was followed for this view and these lights, not only some
    Object.assign(kept, { shape: ready.shape, marched, lights: `${lights}`, isWhole: isWhole || !isAdaptive });
    // Each view has a number, and each view with its lights, by which a pixel tells whether it was followed for this one.
    if (!isMarched) this.seen = (this.seen ?? 0) % 0xffffff + 1; if (!isNear) this.lit = (this.lit ?? 0) % 0xffffff + 1;
    const numbers = new Float32Array([...shape, ...lights, ...rest, time, ...counts, this.lit, 0, 0, 0, 0]); new Uint32Array(numbers.buffer)[numbers.length - 4] = this.seen; device.queue.writeBuffer(this.view, 0, numbers);
    if (isAdaptive) device.queue.writeBuffer(this.sampling, 0, new Float32Array([width, height, (ready.filter ? 3 : 12) / 255, 0]));   // a filter makes small differences large
    const encoder = device.createCommandEncoder(), ran = this.stages = [], spread8 = (n) => Math.ceil(n / GROUP), timed = this.isTiming && this.queries && !this.isReading;
    const stamps = () => { const k = 2 * ran.length; return timed ? { timestampWrites: { querySet: this.queries, beginningOfPassWriteIndex: k, endOfPassWriteIndex: k + 1 } } : {}; };
    const compute = (name, pipeline, values, groups, w, h) => { const pass = encoder.beginComputePass(stamps()); ran.push(name); pass.setPipeline(pipeline); pass.setBindGroup(0, values); for (const [k, group] of [groups].flat().entries()) { pass.setBindGroup(1, group); pass.dispatchWorkgroups(spread8(w[k] ?? w), spread8(h[k] ?? h)); } pass.end(); };
    if (!isMarched && ready.clears) compute('clear', ready.shape.clear, this.values[0], this.groups.clear, BLOCKS.map((b) => Math.ceil(width / b)), BLOCKS.map((b) => Math.ceil(height / b)));
    // The stages of some of the pixels. One that was followed for this view and these lights is left as it is (stages.js).
    const follow = (part, w, h) => { const isListed = part === 'rest', groups = this.groups[part], isDone = part === 'all' && isWhole; for (const [name, pipeline] of [['march', ready.shape.march], ['nearby', ready.shape.nearby], ['look', ready.look.look]]) if (name === 'look' || !isDone) { const values = this.values[name === 'look' ? 1 : 0]; if (!isListed) compute(name, pipeline, values, groups[name], w, h); else { const pass = encoder.beginComputePass(stamps()); ran.push(name); pass.setPipeline(pipeline); pass.setBindGroup(0, values); pass.setBindGroup(1, groups[name]); pass.dispatchWorkgroupsIndirect(this.work, 0); pass.end(); } } };
    if (!isAdaptive) follow('all', width, height);
    else {
      follow('some', Math.ceil(width / 2), Math.ceil(height / 2)); encoder.clearBuffer(this.list, 0, 4);
      const pass = encoder.beginComputePass(stamps()); ran.push('between'); pass.setBindGroup(0, this.groups.between); pass.setPipeline(this.between); pass.dispatchWorkgroups(spread8(width), spread8(height)); pass.setPipeline(this.plan); pass.dispatchWorkgroups(1); pass.end();
      follow('rest');
    }
    const render = (name, view, pipeline, group, share = 1) => { const pass = encoder.beginRenderPass({ colorAttachments: [{ view, loadOp: share < 1 ? 'load' : 'clear', storeOp: 'store' }], ...stamps() }); ran.push(name); pass.setBlendConstant([share, share, share, share]); pass.setPipeline(pipeline); pass.setBindGroup(0, group); if (name !== 'show') pass.setViewport(0, 0, width, height, 0, 1); pass.draw(3); pass.end(); };
    render('gather', into && !ready.filter ? into : this.smooth.createView(), this.gather, this.gathering, 1 / (sample + 1));
    if (ready.filter) {
      const { fields, pipeline } = ready.filter, data = new Float32Array(4); data.set([width, height], fields.size.offset / 4); if (fields.whole) data.set([this.width, this.height], fields.whole.offset / 4); device.queue.writeBuffer(this.filtering, 0, data);
      this.filterGroup ??= device.createBindGroup({ layout: this.filterLayout, entries: [{ binding: 0, resource: { buffer: this.filtering } }, { binding: 1, resource: this.smooth.createView() }, { binding: 2, resource: this.sampler }] }); render('filter', into ?? this.filtered.createView(), pipeline, this.filterGroup);
    }
    if (!into) render('show', this.context.getCurrentTexture().createView(), this.show, this.showing[ready.filter ? 1 : 0]);
    if (timed) { encoder.resolveQuerySet(this.queries, 0, 2 * ran.length, this.answers, 0); encoder.copyBufferToBuffer(this.answers, 0, this.read, 0, 256); }
    device.queue.submit([encoder.finish()]); this.waiting = (this.waiting ?? 0) + 1; const begun = performance.now(); this.settle().finally(() => { const now = performance.now(); this.waiting--; this.finished?.(now - Math.max(begun, this.last ?? 0), now); this.last = now; }); if (timed) this.note([...ran]); return ran;
  }
  /// Writes a scene's own numbers where its programs read them. - Returns: them, to tell whether they changed.
  fill(which, fields, values) {
    const data = new Float32Array((which ? 4096 : 1024) / 4); for (const [name, x] of Object.entries(values)) if (fields[name]) data.set([x].flat(), fields[name].offset / 4);
    this.device.queue.writeBuffer(this.numbers[which], 0, data); return which ? '' : data.slice(0, 16).join();
  }
  /// How long each stage took on the graphics device, in `times`, by name. Only while `isTiming`. A drawing pass may begin before the one before it has ended, and is counted from that end.
  async note(ran) {
    this.isReading = true;
    try { await this.read.mapAsync(GPUMapMode.READ); const at = new BigUint64Array(this.read.getMappedRange()); const times = {}; ran.forEach((name, k) => { times[name] = (times[name] ?? 0) + Number(at[2 * k + 1] - (k && at[2 * k - 1] > at[2 * k] ? at[2 * k - 1] : at[2 * k])) / 1e6; }); this.times = times; this.read.unmap(); } catch { this.times = null; }
    this.isReading = false;
  }
  /// Forgets what was kept, so that the next picture runs every stage. For timing.
  forget() { this.kept = {}; }
  /// Waits until what was drawn is really drawn, to time it.
  settle() { return this.device.queue.onSubmittedWorkDone(); }
}
