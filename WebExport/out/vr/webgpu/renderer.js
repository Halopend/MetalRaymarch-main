// Draws a scene with WebGPU, for one eye at a time. A testing page: the published viewer uses ../renderer.js.
//
// The same passes as the WebGL 2 renderer, from the same shaders, which wgsl.js turns into WGSL: a sixteenth and
// then a quarter of the pixels each way find how far whole blocks of rays are clear, the last one follows every
// ray from there, the app's filters go over its picture, and it is enlarged at the end.
import { shadersFor } from '../shader.js?v=';
import { translate } from './wgsl.js?v=';

const BLOCKS = [16, 4], NUMBERS = 'rg32float', COLORS = 'rgba8unorm-srgb', DEPTH = 'depth24plus';
const SLOT = 256, SLOTS = 128;   // every pass of a frame has its own numbers, one slot each
const CORNERS = `
@vertex fn corners(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f { return vec4f(f32(i32(i == 1u) * 4 - 1), f32(i32(i == 2u) * 4 - 1), 0, 1); }`;
// Where a pixel is comes from the triangle, not from its position: a headset may space its pixels unevenly.
const ENLARGE = `
struct Loose { part: vec2f, whole: vec2f, depth: f32 }
@group(0) @binding(0) var<uniform> loose: Loose;
@group(0) @binding(1) var picture: texture_2d<f32>;
@group(0) @binding(2) var reading: sampler;
struct Corner { @builtin(position) at: vec4f, @location(0) across: vec2f }
@vertex fn corners(@builtin(vertex_index) i: u32) -> Corner { let p = vec2f(f32(i32(i == 1u) * 4 - 1), f32(i32(i == 2u) * 4 - 1)); return Corner(vec4f(p, loose.depth, 1), p * 0.5 + 0.5); }
@fragment fn main(@location(0) across: vec2f) -> @location(0) vec4f {
  let c = textureSampleLevel(picture, reading, clamp(across * loose.part, vec2f(0.5), loose.part - 0.5) / loose.whole, 0).rgb;
  return vec4f(select(1.055 * pow(max(c, vec3f(1e-6)), vec3f(1.0 / 2.4)) - 0.055, 12.92 * c, c <= vec3f(0.0031308)), 1);
}`;
const ENLARGED = { part: { offset: 0, kind: 'vec2' }, whole: { offset: 8, kind: 'vec2' }, depth: { offset: 16, kind: 'float' } };
// The headset's menu: a picture on a rectangle in the room.
const SHEET = `
struct Loose { projection: mat4x4f, view: mat4x4f, middle: vec3f, across: vec3f, upwards: vec3f }
@group(0) @binding(0) var<uniform> loose: Loose;
@group(0) @binding(1) var picture: texture_2d<f32>;
@group(0) @binding(2) var reading: sampler;
struct Corner { @builtin(position) at: vec4f, @location(0) on: vec2f }
@vertex fn corners(@builtin(vertex_index) i: u32) -> Corner { let c = vec2f(f32(i & 1u), f32(i >> 1u)); return Corner(loose.projection * loose.view * vec4f(loose.middle + (c.x - 0.5) * loose.across + (c.y - 0.5) * loose.upwards, 1), vec2f(c.x, 1 - c.y)); }
@fragment fn main(@location(0) on: vec2f) -> @location(0) vec4f { return textureSampleLevel(picture, reading, on, 0); }`;
const SHEETED = { projection: { offset: 0, kind: 'mat4' }, view: { offset: 64, kind: 'mat4' }, middle: { offset: 128, kind: 'vec3' }, across: { offset: 144, kind: 'vec3' }, upwards: { offset: 160, kind: 'vec3' } };

/// `texture(picture, where)` as `textureLod(picture, where, 0.0)`: WGSL lets a shader ask for the nearest size only where every pixel takes the same path.
function level(glsl) {
  let made = '', from = 0;
  for (let at; (at = glsl.indexOf('texture(', from)) >= 0;) {
    if (/\w/.test(glsl[at - 1] ?? '')) { made += glsl.slice(from, at + 8); from = at + 8; continue; }
    let end = at + 8; for (let open = 1; open && end < glsl.length; end++) open += glsl[end] === '(' ? 1 : glsl[end] === ')' ? -1 : 0;
    made += `${glsl.slice(from, at)}textureLod(${glsl.slice(at + 8, end - 1)}, 0.0)`; from = end;
  }
  return made + glsl.slice(from);
}

export class Renderer {
  /// A renderer for a page's canvas.
  static async open(canvas) {
    if (!navigator.gpu) throw new Error('This browser has no WebGPU, which this testing page draws with.');
    const adapter = await navigator.gpu.requestAdapter({ powerPreference: 'high-performance', xrCompatible: !!navigator.xr }); if (!adapter) throw new Error('This device gives the page no WebGPU.');
    const device = await adapter.requestDevice(), context = canvas.getContext('webgpu'), format = navigator.gpu.getPreferredCanvasFormat(); if (!context) throw new Error('The picture cannot be drawn with WebGPU here.');
    context.configure({ device, format, alphaMode: 'opaque' }); const renderer = new Renderer(device, context, format);
    device.lost.then((why) => { if (why.reason !== 'destroyed') renderer.lost?.(); }); device.addEventListener('uncapturederror', (e) => { console.error(e.error); renderer.problems.add(`WebGPU: ${e.error.message.split('\n')[0].slice(0, 200)}`); }); return renderer;
  }
  /// What a headset's session is asked for, and whether this browser can give it.
  get session() { return { requiredFeatures: ['webgpu'], optionalFeatures: ['local', 'hand-tracking'] }; }
  get canWear() { return typeof XRGPUBinding === 'function'; }
  get name() { return 'WebGPU'; }

  constructor(device, context, format) {
    this.device = device; this.context = context; this.format = format; this.width = this.height = 0; this.used = 0; this.frame = null; this.old = []; this.problems = new Set(); this.shows = new Map();
    const numbers = { binding: 0, visibility: GPUShaderStage.VERTEX | GPUShaderStage.FRAGMENT, buffer: { type: 'uniform', hasDynamicOffset: true } };
    const layout = (sampleType, type) => device.createBindGroupLayout({ entries: [numbers, { binding: 1, visibility: GPUShaderStage.FRAGMENT, texture: { sampleType } }, { binding: 2, visibility: GPUShaderStage.FRAGMENT, sampler: { type } }] });
    this.layouts = { [NUMBERS]: layout('unfilterable-float', 'non-filtering'), [COLORS]: layout('float', 'filtering') };
    this.samplers = { [NUMBERS]: device.createSampler(), [COLORS]: device.createSampler({ magFilter: 'linear', minFilter: 'linear' }) };
    this.pool = device.createBuffer({ size: SLOT * SLOTS, usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST }); this.bytes = new ArrayBuffer(SLOT); this.data = new DataView(this.bytes);
    this.nothing = this.texture(NUMBERS, 1, 1); this.groups = new WeakMap(); this.enlarge = device.createShaderModule({ code: ENLARGE });
  }
  texture(format, width, height, usage = GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.TEXTURE_BINDING) { const texture = this.device.createTexture({ format, size: [width, height], usage }), view = texture.createView(); return { texture, view, format }; }
  /// A picture together with this frame's numbers, as a shader takes them.
  group(picture) {
    let group = this.groups.get(picture.view);
    if (!group) this.groups.set(picture.view, group = this.device.createBindGroup({ layout: this.layouts[picture.format], entries: [{ binding: 0, resource: { buffer: this.pool, size: SLOT } }, { binding: 1, resource: picture.view }, { binding: 2, resource: this.samplers[picture.format] }] }));
    return group;
  }
  /// How a shader module draws into a place of this kind. `reads` is the kind of picture it reads.
  pipeline(module, reads, format, { depth = null, isBlended = false, topology = 'triangle-list' } = {}) {
    return {
      layout: this.device.createPipelineLayout({ bindGroupLayouts: [this.layouts[reads]] }), vertex: { module, entryPoint: 'corners' }, primitive: { topology },
      fragment: { module, entryPoint: 'main', targets: [{ format, ...(isBlended ? { blend: { color: { srcFactor: 'src-alpha', dstFactor: 'one-minus-src-alpha' }, alpha: { srcFactor: 'one', dstFactor: 'one-minus-src-alpha' } } } : {}) }] },
      ...(depth ? { depthStencil: { format: depth, depthWriteEnabled: true, depthCompare: 'always' } } : {}),
    };
  }
  /// The last step's pipeline for a place of this kind, made when first needed.
  show(name, module, target, options) {
    const key = `${name} ${target.format} ${target.depthFormat ?? ''}`; let made = this.shows.get(key);
    if (!made) this.shows.set(key, made = this.device.createRenderPipeline(this.pipeline(module, COLORS, target.format, { ...options, depth: target.depthFormat })));
    return made;
  }
  /// Writes a pass's numbers into a slot of their own. - Returns: where the slot begins.
  numbers(fields, values) {
    const { data } = this, offset = SLOT * (this.used++ % SLOTS); new Uint8Array(this.bytes).fill(0);
    for (const [name, value] of Object.entries(values)) {
      const field = fields[name]; if (!field || value == null) continue;
      if (field.kind === 'int') data.setInt32(field.offset, value, true); else if (field.kind === 'float') data.setFloat32(field.offset, value, true); else for (let k = 0; k < value.length; k++) data.setFloat32(field.offset + 4 * k, value[k], true);
    }
    this.device.queue.writeBuffer(this.pool, offset, this.bytes); return offset;
  }
  /// One pass: a pipeline, the picture it reads, its numbers, and where on which picture it draws.
  pass(encoder, pipeline, reads, offset, onto, [x, y, width, height], { isKept = false, depth = null, count = 3 } = {}) {
    const pass = encoder.beginRenderPass({
      colorAttachments: [{ view: onto, loadOp: isKept ? 'load' : 'clear', storeOp: 'store', clearValue: [0, 0, 0, 1] }],
      ...(depth ? { depthStencilAttachment: { view: depth, depthLoadOp: 'load', depthStoreOp: 'store' } } : {}),
    });
    pass.setPipeline(pipeline); pass.setBindGroup(0, this.group(reads), [offset]); pass.setViewport(x, y, width, height, 0, 1); pass.draw(count); pass.end();
  }
  /// The commands of the frame a headset began, or of this one picture, which are sent at once.
  commands(record) {
    if (this.frame) return record(this.frame);
    this.used = 0; const encoder = this.device.createCommandEncoder(); record(encoder); this.send(encoder);
  }
  send(encoder) { this.device.queue.submit([encoder.finish()]); for (const t of this.old.splice(0)) t.destroy(); }

  /// Translates and compiles a scene while the page goes on.
  /// - Parameter shaders: its shaders, where they are not the scene's own: an animation's are blended from two scenes'.
  async prepare(scene, shaders = shadersFor(scene)) {
    const { device } = this, { blocks, picture, filter, isMoving } = shaders;
    const made = await Promise.all([[blocks, NUMBERS, NUMBERS], [picture, NUMBERS, COLORS], [filter, COLORS, COLORS]].map(async ([glsl, reads, format]) => {
      if (!glsl) return null; const { code, fields } = await translate(level(glsl)), module = device.createShaderModule({ code: code + CORNERS });
      try { return { pipeline: await device.createRenderPipelineAsync(this.pipeline(module, reads, format)), fields }; } catch (problem) {
        const said = (await module.getCompilationInfo()).messages.filter((m) => m.type === 'error').map((m) => `${m.lineNum}: ${m.message}`).join('\n');
        throw new Error(`The scene's shader does not compile: ${(said || problem.message).trim().slice(0, 600)}`);
      }
    }));
    return { scene, isMoving, blocks: made[0], picture: made[1], filter: made[2] };
  }
  forget() {}

  /// Makes room for a picture of at least this size.
  fit(width, height) {
    if (width <= this.width && height <= this.height) return;
    this.width = Math.max(this.width, width); this.height = Math.max(this.height, height);
    this.old.push(...[...(this.clear ?? []), this.drawn, this.filtered].filter(Boolean).map((p) => p.texture));
    this.clear = BLOCKS.map((b) => this.texture(NUMBERS, Math.ceil(this.width / b), Math.ceil(this.height / b))); this.drawn = this.texture(COLORS, this.width, this.height); this.filtered = this.texture(COLORS, this.width, this.height);
  }

  /// - Parameter view: { eye, right, up, forward, window: [left, bottom, width, height] one unit ahead, viewer, away, metre, span }, as ../renderer.js takes it.
  /// - Parameter size: the picture's width and height in pixels.
  /// - Parameter target: { view, format, x, y, width, height }: a place on a picture, counted from its top, and for a headset `depthView`, `depthFormat` and `depth`, which says how far away it takes the picture to be.
  draw(ready, view, size, target, { time = 0, steps = 1000 } = {}) {
    const { scene } = ready, [width, height] = size, v = scene.palette, turn = (x) => x - Math.trunc(x); this.fit(width, height);
    const c = scene.clearing, m = view.metre, radius = c ? c.radius * m : 0, fade = c ? Math.max(c.fade * m, 1e-4) : 0, reach = radius * (c?.squareness > 0 ? Math.sqrt(3) : 1) + 2 * fade, hue = turn(v.hued ?? v.hueSpeed * time) * 2 * Math.PI;
    const seen = {
      eye: view.eye, right: view.right, up: view.up, forward: view.forward, window: view.window, size: [width, height], span: view.span ?? [view.window[2] / 2, view.window[3] / 2], lean: view.lean ?? [0, 0], far: scene.far * Math.max(m, 1), time,
      turned: turn(v.offset + (v.cycled ?? v.cycling * time)), morph: ready.morph ?? 0, hue: [Math.cos(hue), Math.sin(hue)], most: steps, viewer: [...view.viewer, 0], clearing: [radius, c?.squareness ?? 0, fade, c?.strength ?? 0], reach: reach * reach, held0: scene.held?.[0]?.values, held1: scene.held?.[1]?.values,
    };
    this.commands((encoder) => {
      let coarser = 0;
      if (ready.blocks) BLOCKS.forEach((block, k) => {
        this.pass(encoder, ready.blocks.pipeline, k ? this.clear[k - 1] : this.nothing, this.numbers(ready.blocks.fields, { ...seen, block, coarser }), this.clear[k].view, [0, 0, Math.ceil(width / block), Math.ceil(height / block)]); coarser = block;
      });
      this.pass(encoder, ready.picture.pipeline, this.clear.at(-1), this.numbers(ready.picture.fields, seen), this.drawn.view, [0, 0, width, height]);
      let picture = this.drawn;
      if (ready.filter) { this.pass(encoder, ready.filter.pipeline, picture, this.numbers(ready.filter.fields, { size: [width, height], whole: [this.width, this.height] }), this.filtered.view, [0, 0, width, height]); picture = this.filtered; }
      this.last = { picture, width, height }; this.put(encoder, target);
    });
  }
  /// Shows the picture just drawn once more, somewhere else.
  again(target) { this.commands((encoder) => this.put(encoder, target)); }
  put(encoder, target) {
    const { picture, width, height } = this.last, offset = this.numbers(ENLARGED, { part: [width, height], whole: [this.width, this.height], depth: Math.min(Math.max(target.depth ?? 0, 0), 1) });
    this.pass(encoder, this.show('enlarge', this.enlarge, target), picture, offset, target.view, [target.x, target.y, target.width, target.height], { isKept: !target.isNew, depth: target.depthView });
  }

  /// The page's canvas as a place to draw, and the same emptied.
  onto(width, height) { return { view: this.context.getCurrentTexture().createView(), format: this.format, x: 0, y: 0, width, height, isNew: true }; }
  /// Waits until what was drawn is really drawn, to time it.
  settle() { return this.device.queue.onSubmittedWorkDone(); }
  blank() { this.commands((encoder) => encoder.beginRenderPass({ colorAttachments: [{ view: this.context.getCurrentTexture().createView(), loadOp: 'clear', storeOp: 'store', clearValue: [0, 0, 0, 1] }] }).end()); }

  /// Joins a headset's session. `isShallow` asks for a picture without depth. There is no `isRough` here: a WebGPU layer's edges are never smoothed,
  /// so this stack always does what `smooth=0` asks of WebGL 2.
  /// - Returns: { width, height, begin(), target(view), end(), problem() }, as ../renderer.js gives it.
  async wear(session, { isShallow = false } = {}) {
    const { device } = this, binding = new XRGPUBinding(session, device), format = binding.getPreferredColorFormat();
    const layer = binding.createProjectionLayer({ colorFormat: format, ...(isShallow ? {} : { depthStencilFormat: DEPTH }) }); session.updateRenderState({ layers: [layer], depthNear: 0.05, depthFar: 1000 });
    return {
      get width() { return layer.textureWidth; }, get height() { return layer.textureHeight; },
      begin: () => { this.used = 0; this.frame = device.createCommandEncoder(); },
      // An eye's place, emptied. The headset takes the picture's depth to say how far away it is.
      target: (view) => {
        const image = binding.getViewSubImage(layer, view), part = image.viewport; if (!part?.width) return null;
        const about = image.getViewDescriptor(), color = image.colorTexture.createView(about), depthView = image.depthStencilTexture?.createView(about) ?? null;
        this.frame.beginRenderPass({
          colorAttachments: [{ view: color, loadOp: 'clear', storeOp: 'store', clearValue: [0.06, 0.04, 0.12, 1] }],
          ...(depthView ? { depthStencilAttachment: { view: depthView, depthLoadOp: 'clear', depthStoreOp: 'store', depthClearValue: 1 } } : {}),
        }).end();
        return { view: color, format, depthView, depthFormat: depthView ? DEPTH : null, x: part.x, y: part.y, width: part.width, height: part.height, isDownward: true };
      },
      end: () => { const encoder = this.frame; this.frame = null; if (encoder) this.send(encoder); },
      problem: () => { const [first] = this.problems; this.problems.clear(); return first ?? null; },
    };
  }
  /// The headset's menu as this renderer draws it.
  sheet() {
    const { device } = this, module = device.createShaderModule({ code: SHEET }); let picture = null;
    return {
      load: (canvas) => {
        picture ??= this.texture('rgba8unorm', canvas.width, canvas.height, GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST | GPUTextureUsage.RENDER_ATTACHMENT); picture.format = COLORS;   // read as colors are, with the pixels between
        device.queue.copyExternalImageToTexture({ source: canvas }, { texture: picture.texture }, [canvas.width, canvas.height]);
      },
      show: (target, projection, view, middle, across, upwards) => {
        if (!picture) return; const offset = this.numbers(SHEETED, { projection, view, middle, across, upwards });
        this.commands((encoder) => this.pass(encoder, this.show('sheet', module, target, { isBlended: true, topology: 'triangle-strip' }), picture, offset, target.view, [target.x, target.y, target.width, target.height], { isKept: true, depth: target.depthView, count: 4 }));
      },
    };
  }
}
