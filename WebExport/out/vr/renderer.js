// Draws a scene with WebGL 2, for one eye at a time.
//
// Three passes, as in the engine: a sixteenth and then a quarter of the pixels each way find how far whole
// blocks of rays are clear, and the last one follows every ray from there. Its picture may have fewer
// pixels than the display. The app's filters go over it, and it is enlarged at the end.
import { shadersFor } from './shader.js?v=';

const VERTEX = `#version 300 es
void main() { gl_Position = vec4(gl_VertexID == 1 ? 3 : -1, gl_VertexID == 2 ? 3 : -1, 0, 1); }`;
// Where a pixel is comes from the triangle, not from gl_FragCoord: a headset may space its pixels unevenly.
const SPREAD = `#version 300 es
uniform float depth; out vec2 across; void main() { gl_Position = vec4(gl_VertexID == 1 ? 3 : -1, gl_VertexID == 2 ? 3 : -1, depth, 1); across = gl_Position.xy * 0.5 + 0.5; }`;
const ENLARGE = `#version 300 es
precision highp float; uniform sampler2D picture; uniform vec2 part, whole; in vec2 across; out vec4 shown;
void main() { vec2 at = across * part; vec3 c = texture(picture, clamp(at, vec2(0.5), part - 0.5) / whole).rgb;
  shown = vec4(mix(1.055 * pow(max(c, 1e-6), vec3(1.0 / 2.4)) - 0.055, 12.92 * c, lessThanEqual(c, vec3(0.0031308))), 1); }`;
const BLOCKS = [16, 4];
// The headset's menu: a picture on a rectangle in the room.
const SHEET = `#version 300 es
uniform mat4 projection, view; uniform vec3 middle, across, upwards; out vec2 at;
void main() { vec2 c = vec2(gl_VertexID & 1, gl_VertexID >> 1); at = vec2(c.x, 1.0 - c.y); gl_Position = projection * view * vec4(middle + (c.x - 0.5) * across + (c.y - 0.5) * upwards, 1); }`;
const SHOWN = `#version 300 es
precision highp float; uniform sampler2D picture; in vec2 at; out vec4 shown; void main() { shown = texture(picture, at); }`;

export class Renderer {
  /// A renderer for a page's canvas.
  static async open(canvas, Kind = Renderer) {
    const gl = canvas.getContext('webgl2', { antialias: false, alpha: false, depth: false, stencil: false, powerPreference: 'high-performance', xrCompatible: !!navigator.xr });
    if (!gl) throw new Error('This browser has no WebGL 2, which the page draws with.');
    const renderer = new Kind(gl); canvas.addEventListener('webglcontextlost', (e) => { e.preventDefault(); renderer.lost?.(); }); return renderer;
  }
  /// What a headset's session is asked for, and whether this browser can give it.
  get session() { return { optionalFeatures: ['local', 'hand-tracking'] }; }
  get canWear() { return true; }
  get name() { return 'WebGL 2'; }
  /// - Parameter gl: a WebGL 2 context.
  constructor(gl) {
    this.gl = gl;
    if (!gl.getExtension('EXT_color_buffer_float')) throw new Error('This device cannot draw into the number textures the page needs.');
    this.parallel = gl.getExtension('KHR_parallel_shader_compile'); this.empty = gl.createVertexArray(); this.width = this.height = 0;
    this.enlarge = this.locate(this.link(this.begin(ENLARGE, SPREAD)));
  }
  begin(fragment, vertex = VERTEX) {
    const { gl } = this, program = gl.createProgram();
    for (const [kind, source] of [[gl.VERTEX_SHADER, vertex], [gl.FRAGMENT_SHADER, fragment]]) { const shader = gl.createShader(kind); gl.shaderSource(shader, source); gl.compileShader(shader); gl.attachShader(program, shader); }
    gl.linkProgram(program); return program;
  }
  link(program) {
    const { gl } = this; if (gl.getProgramParameter(program, gl.LINK_STATUS)) return program;
    const why = gl.isContextLost() ? 'the graphics device was lost' : gl.getAttachedShaders(program).map((s) => gl.getShaderInfoLog(s)).concat(gl.getProgramInfoLog(program)).filter(Boolean).join('\n');
    this.discard(program); throw new Error(`The scene's shader does not compile: ${why.trim().slice(0, 600)}`);
  }
  discard(program) { const { gl } = this; for (const s of gl.getAttachedShaders(program) ?? []) gl.deleteShader(s); gl.deleteProgram(program); }
  locate(program) {
    const { gl } = this, at = {}; for (let i = gl.getProgramParameter(program, gl.ACTIVE_UNIFORMS) - 1; i >= 0; i--) { const { name } = gl.getActiveUniform(program, i); at[name] = gl.getUniformLocation(program, name); }
    return { program, at };
  }
  /// Compiles a scene while the page goes on, where the browser can do that.
  /// - Parameter shaders: its shaders, where they are not the scene's own: an animation's are blended from two scenes'.
  async prepare(scene, shaders = shadersFor(scene)) {
    const { gl } = this, { blocks, picture, filter, isMoving } = shaders, begun = [blocks, picture, filter].map((s) => s && this.begin(s));
    if (this.parallel) while (begun.some((p) => p && !gl.isContextLost() && !gl.getProgramParameter(p, this.parallel.COMPLETION_STATUS_KHR))) await new Promise((next) => setTimeout(next, 30));
    try { const made = begun.map((x) => x && this.locate(this.link(x))); return { scene, isMoving, blocks: made[0], picture: made[1], filter: made[2] }; } catch (problem) { for (const p of begun) if (p && gl.isProgram(p)) this.discard(p); throw problem; }
  }
  forget(ready) { for (const p of [ready.blocks, ready.picture, ready.filter]) if (p) this.discard(p.program); }

  /// Makes room for a picture of at least this size.
  fit(width, height) {
    if (width <= this.width && height <= this.height) return;
    const { gl } = this; this.width = Math.max(this.width, width); this.height = Math.max(this.height, height);
    const make = (old, format, w, h, filter) => {
      if (old) { gl.deleteTexture(old.texture); gl.deleteFramebuffer(old.frame); }
      const texture = gl.createTexture(), frame = gl.createFramebuffer(); gl.bindTexture(gl.TEXTURE_2D, texture); gl.texStorage2D(gl.TEXTURE_2D, 1, format, w, h);
      for (const [k, v] of [[gl.TEXTURE_MIN_FILTER, filter], [gl.TEXTURE_MAG_FILTER, filter], [gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE], [gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE]]) gl.texParameteri(gl.TEXTURE_2D, k, v);
      gl.bindFramebuffer(gl.FRAMEBUFFER, frame); gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, texture, 0); return { texture, frame };
    };
    this.clear = BLOCKS.map((b, k) => make(this.clear?.[k], gl.RG32F, Math.ceil(this.width / b), Math.ceil(this.height / b), gl.NEAREST)); [this.drawn, this.filtered] = [this.drawn, this.filtered].map((old) => make(old, gl.SRGB8_ALPHA8, this.width, this.height, gl.LINEAR));
  }

  /// - Parameter view: { eye, right, up, forward, window: [left, bottom, width, height] one unit ahead, viewer, away, metre, span }, in the scene's
  ///   space. `span` is half the whole view's size where `window` is only a part of it, and `lean` where its middle is when that is not straight ahead
  ///   (the vignette is drawn around it). `metre` is how many of the scene's units one metre of the wearer is, and `away` how far the eye is from the viewer's middle.
  /// - Parameter size: the picture's width and height in pixels.
  /// - Parameter target: { frame, x, y, width, height }, where it goes, and for a headset `depth`, which says from -1 to 1 how far away it takes the picture to be.
  draw(ready, view, size, target, { time = 0, steps = 1000 } = {}) {
    const { gl } = this, { scene } = ready, [width, height] = size, v = scene.palette, turn = (x) => x - Math.trunc(x); this.fit(width, height);
    const c = scene.clearing, m = view.metre, radius = c ? c.radius * m : 0, fade = c ? Math.max(c.fade * m, 1e-4) : 0, reach = radius * (c?.squareness > 0 ? Math.sqrt(3) : 1) + 2 * fade, hue = turn(v.hued ?? v.hueSpeed * time) * 2 * Math.PI;
    gl.bindVertexArray(this.empty); for (const k of [gl.BLEND, gl.DEPTH_TEST, gl.CULL_FACE, gl.SCISSOR_TEST]) gl.disable(k); gl.activeTexture(gl.TEXTURE0);
    const use = ({ program, at }) => {
      gl.useProgram(program);
      for (const name of ['eye', 'right', 'up', 'forward']) if (at[name]) gl.uniform3fv(at[name], view[name]);
      gl.uniform4fv(at.window ?? null, view.window); gl.uniform2f(at.size ?? null, width, height); gl.uniform2f(at.span ?? null, ...(view.span ?? [view.window[2] / 2, view.window[3] / 2])); gl.uniform2f(at.lean ?? null, ...(view.lean ?? [0, 0]));
      gl.uniform1f(at.far ?? null, scene.far * Math.max(m, 1)); gl.uniform1f(at.time ?? null, time); gl.uniform1f(at.turned ?? null, turn(v.offset + (v.cycled ?? v.cycling * time))); gl.uniform1f(at.morph ?? null, ready.morph ?? 0); gl.uniform2f(at.hue ?? null, Math.cos(hue), Math.sin(hue));
      if (scene.live) gl.uniform1fv(at['knob[0]'] ?? null, scene.parameters);
      scene.held?.forEach((h, k) => gl.uniform3fv(at[`held${k}`] ?? null, h.values)); gl.uniform1i(at.most ?? null, steps); gl.uniform4f(at.viewer ?? null, ...view.viewer, 0); gl.uniform4f(at.clearing ?? null, radius, c?.squareness ?? 0, fade, c?.strength ?? 0); gl.uniform1f(at.reach ?? null, reach * reach);
      return at;
    };
    if (ready.blocks) {
      const at = use(ready.blocks); let coarser = 0;
      BLOCKS.forEach((block, k) => {
        gl.bindFramebuffer(gl.FRAMEBUFFER, this.clear[k].frame); gl.bindTexture(gl.TEXTURE_2D, k ? this.clear[k - 1].texture : null); gl.viewport(0, 0, Math.ceil(width / block), Math.ceil(height / block));
        gl.uniform1i(at.block, block); gl.uniform1i(at.coarser, coarser); gl.drawArrays(gl.TRIANGLES, 0, 3); coarser = block;
      });
    }
    this.follow(ready, use, width, height);
    let picture = this.drawn;
    if (ready.filter) {
      gl.useProgram(ready.filter.program); gl.bindFramebuffer(gl.FRAMEBUFFER, this.filtered.frame); gl.bindTexture(gl.TEXTURE_2D, picture.texture);
      gl.uniform2f(ready.filter.at.size, width, height); gl.uniform2f(ready.filter.at.whole ?? null, this.width, this.height); gl.drawArrays(gl.TRIANGLES, 0, 3); picture = this.filtered;
    }
    const { program, at } = this.enlarge; gl.useProgram(program); gl.bindFramebuffer(gl.FRAMEBUFFER, target.frame); gl.bindTexture(gl.TEXTURE_2D, picture.texture); gl.viewport(target.x, target.y, target.width, target.height);
    gl.uniform2f(at.part, width, height); gl.uniform2f(at.whole, this.width, this.height); gl.uniform1f(at.depth, target.depth ?? 0);
    if (target.depth !== undefined) { gl.enable(gl.DEPTH_TEST); gl.depthFunc(gl.ALWAYS); gl.depthMask(true); }
    gl.drawArrays(gl.TRIANGLES, 0, 3); gl.disable(gl.DEPTH_TEST); gl.bindTexture(gl.TEXTURE_2D, null); this.last = { picture, width, height };
  }
  /// Follows every ray to its end and colours what it meets, into `drawn`.
  follow(ready, use, width, height) {
    const { gl } = this; use(ready.picture); gl.bindFramebuffer(gl.FRAMEBUFFER, this.drawn.frame); gl.bindTexture(gl.TEXTURE_2D, this.clear.at(-1).texture); gl.viewport(0, 0, width, height); gl.drawArrays(gl.TRIANGLES, 0, 3);
  }
  /// The page's canvas as a place to draw, and the same emptied.
  onto(width, height) { return { frame: null, x: 0, y: 0, width, height }; }
  /// Waits until what was drawn is really drawn, to time it.
  async settle() { const { gl } = this; gl.bindFramebuffer(gl.FRAMEBUFFER, null); gl.readPixels(0, 0, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array(4)); }
  blank() { const { gl } = this; gl.bindFramebuffer(gl.FRAMEBUFFER, null); gl.clearColor(0, 0, 0, 1); gl.clear(gl.COLOR_BUFFER_BIT); }

  /// Joins a headset's session. `isRough` asks for a picture without smoothed edges, `isShallow` for one without depth.
  /// - Returns: { width, height, begin(), target(view), end(), problem() }: a frame begins, each eye has a place to draw, the frame ends.
  async wear(session, { isRough = false, isShallow = false } = {}) {
    const { gl } = this; await gl.makeXRCompatible(); const layer = new XRWebGLLayer(session, gl, { ...(isRough ? { antialias: false } : {}), ...(isShallow ? { depth: false } : {}) });   // with the depth and smoothing the browser chooses: other settings gave an empty view on Vision Pro
    session.updateRenderState({ baseLayer: layer, depthNear: 0.05, depthFar: 1000 });
    return {
      get width() { return layer.framebufferWidth; }, get height() { return layer.framebufferHeight; },
      begin() { gl.bindFramebuffer(gl.FRAMEBUFFER, layer.framebuffer); gl.clearColor(0.06, 0.04, 0.12, 1); gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT); },
      target(view) { const part = layer.getViewport(view); return part?.width ? { frame: layer.framebuffer, x: part.x, y: part.y, width: part.width, height: part.height } : null; },
      end() {}, problem() { const code = gl.getError(); return code ? `WebGL error ${code}.` : null; },
    };
  }
  /// The headset's menu as this renderer draws it.
  sheet() {
    const { gl } = this, { program, at } = this.locate(this.link(this.begin(SHOWN, SHEET))), texture = gl.createTexture(); gl.bindTexture(gl.TEXTURE_2D, texture);
    for (const [k, v] of [[gl.TEXTURE_MIN_FILTER, gl.LINEAR], [gl.TEXTURE_MAG_FILTER, gl.LINEAR], [gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE], [gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE]]) gl.texParameteri(gl.TEXTURE_2D, k, v);
    return {
      load: (canvas) => { gl.bindTexture(gl.TEXTURE_2D, texture); gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, canvas); gl.bindTexture(gl.TEXTURE_2D, null); },
      show: (target, projection, view, middle, across, upwards) => {
        gl.bindFramebuffer(gl.FRAMEBUFFER, target.frame); gl.viewport(target.x, target.y, target.width, target.height); gl.useProgram(program); gl.bindVertexArray(this.empty); gl.activeTexture(gl.TEXTURE0); gl.bindTexture(gl.TEXTURE_2D, texture);
        gl.enable(gl.DEPTH_TEST); gl.depthFunc(gl.ALWAYS); gl.enable(gl.BLEND); gl.blendFunc(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA); gl.uniformMatrix4fv(at.projection, false, projection); gl.uniformMatrix4fv(at.view, false, view);
        gl.uniform3fv(at.middle, middle); gl.uniform3fv(at.across, across); gl.uniform3fv(at.upwards, upwards); gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4); gl.disable(gl.BLEND); gl.disable(gl.DEPTH_TEST);
      },
    };
  }
  /// Shows the picture just drawn once more, somewhere else.
  again(target) {
    const { gl } = this, { program, at } = this.enlarge, { picture, width, height } = this.last; gl.useProgram(program); gl.bindVertexArray(this.empty); gl.bindFramebuffer(gl.FRAMEBUFFER, target.frame); gl.activeTexture(gl.TEXTURE0); gl.bindTexture(gl.TEXTURE_2D, picture.texture);
    gl.viewport(target.x, target.y, target.width, target.height); gl.uniform2f(at.part, width, height); gl.uniform2f(at.whole, this.width, this.height); gl.uniform1f(at.depth, target.depth ?? 0);
    if (target.depth !== undefined) { gl.enable(gl.DEPTH_TEST); gl.depthFunc(gl.ALWAYS); gl.depthMask(true); }
    gl.drawArrays(gl.TRIANGLES, 0, 3); gl.disable(gl.DEPTH_TEST); gl.bindTexture(gl.TEXTURE_2D, null);
  }
}
