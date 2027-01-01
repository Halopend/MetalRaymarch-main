// The fragments engine: WebGL 2, with each scene's shader put together from fragments (../shader.js) and run on the pixels that need it.
//
// Every second pixel each way is drawn first. Where the four around a gap agree, the gap is filled from them. Elsewhere its
// rays are followed like any other. The pass between marks those pixels in a depth buffer, so the graphics hardware skips the
// others and packs the rays that are left. The law is the app's Adaptive Sampling (Threshold-engine, ShaderLibrary.interpolation):
// what is thinner than two pixels can lie between four that agree.
import { Renderer as Plain } from '../renderer.js?v=';
import { shadersFor } from '../shader.js?v=';
import { Steady } from './steady.js?v=';

const BETWEEN = `#version 300 es
precision highp float; precision highp int; precision highp sampler2D;
uniform sampler2D colors, depths; uniform ivec2 most; uniform float alike; layout(location = 0) out vec4 shown;
void main() {
  ivec2 id = ivec2(gl_FragCoord.xy), a = id >> 1, b = a + 1, odd = id & 1; gl_FragDepth = 0.0;
  vec3 c = texelFetch(colors, a, 0).rgb; shown = vec4(c, 1); if (odd == ivec2(0)) return;
  if (any(greaterThan(b, most))) { gl_FragDepth = 1.0; return; }
  vec3 r = texelFetch(colors, ivec2(b.x, a.y), 0).rgb, u = texelFetch(colors, ivec2(a.x, b.y), 0).rgb, d = texelFetch(colors, b, 0).rgb;
  vec4 t = vec4(texelFetch(depths, a, 0).x, texelFetch(depths, ivec2(b.x, a.y), 0).x, texelFetch(depths, ivec2(a.x, b.y), 0).x, texelFetch(depths, b, 0).x);
  float near = min(min(t.x, t.y), min(t.z, t.w)), far = max(max(t.x, t.y), max(t.z, t.w));
  vec3 apart = sqrt(max(max(c, r), max(u, d))) - sqrt(min(min(c, r), min(u, d)));
  if (max(apart.r, max(apart.g, apart.b)) > alike || (far > 0.0 && (near <= 0.0 || far > 1.05 * near))) { gl_FragDepth = 1.0; return; }
  shown = vec4(odd.y == 0 ? 0.5 * (c + r) : odd.x == 0 ? 0.5 * (c + u) : 0.25 * (c + r + u + d), 1);
}`;

export class Renderer extends Plain {
  static async open(canvas) { return super.open(canvas, this); }
  /// How a headset's Detail is chosen.
  pace(period) { return new Steady(0.5, 0.3, period); }
  get name() { return 'WebGL 2, fragments'; }
  constructor(gl) { super(gl); this.between = this.locate(this.link(this.begin(BETWEEN))); gl.useProgram(this.between.program); gl.uniform1i(this.between.at.depths, 1); }
  prepare(scene, shaders = shadersFor(scene)) { return super.prepare(scene, { ...shaders, picture: shaders.sampled }); }
  fit(width, height) {
    if (width <= this.width && height <= this.height) return;
    super.fit(width, height); const { gl } = this, w = Math.ceil(this.width / 2), h = Math.ceil(this.height / 2), old = this.some;
    if (old) { gl.deleteTexture(old.colors); gl.deleteTexture(old.depths); gl.deleteFramebuffer(old.frame); gl.deleteRenderbuffer(old.marks); }
    const texture = (format) => { const made = gl.createTexture(); gl.bindTexture(gl.TEXTURE_2D, made); gl.texStorage2D(gl.TEXTURE_2D, 1, format, w, h); for (const k of [gl.TEXTURE_MIN_FILTER, gl.TEXTURE_MAG_FILTER]) gl.texParameteri(gl.TEXTURE_2D, k, gl.NEAREST); return made; };
    const some = this.some = { colors: texture(gl.SRGB8_ALPHA8), depths: texture(gl.R32F), frame: gl.createFramebuffer(), marks: gl.createRenderbuffer() };
    gl.bindFramebuffer(gl.FRAMEBUFFER, some.frame); [some.colors, some.depths].forEach((t, k) => gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0 + k, gl.TEXTURE_2D, t, 0)); gl.drawBuffers([gl.COLOR_ATTACHMENT0, gl.COLOR_ATTACHMENT1]);
    gl.bindRenderbuffer(gl.RENDERBUFFER, some.marks); gl.renderbufferStorage(gl.RENDERBUFFER, gl.DEPTH_COMPONENT16, this.width, this.height);
    gl.bindFramebuffer(gl.FRAMEBUFFER, this.drawn.frame); gl.framebufferRenderbuffer(gl.FRAMEBUFFER, gl.DEPTH_ATTACHMENT, gl.RENDERBUFFER, some.marks);
  }
  follow(ready, use, width, height) {
    const { gl, some, between } = this, w = Math.ceil(width / 2), h = Math.ceil(height / 2), cleared = this.clear.at(-1).texture, all = () => gl.drawArrays(gl.TRIANGLES, 0, 3);
    const { at } = ready.picture;
    use(ready.picture); gl.uniform1i(at.stride, 2); gl.bindTexture(gl.TEXTURE_2D, cleared); gl.bindFramebuffer(gl.FRAMEBUFFER, some.frame); gl.viewport(0, 0, w, h); all();
    gl.bindFramebuffer(gl.FRAMEBUFFER, this.drawn.frame); gl.viewport(0, 0, width, height); gl.enable(gl.DEPTH_TEST); gl.depthFunc(gl.ALWAYS); gl.depthMask(true);
    gl.useProgram(between.program); gl.uniform2i(between.at.most, w - 1, h - 1); gl.uniform1f(between.at.alike, (ready.filter ? 3 : 12) / 255);   // a filter makes small differences large
    gl.bindTexture(gl.TEXTURE_2D, some.colors); gl.activeTexture(gl.TEXTURE1); gl.bindTexture(gl.TEXTURE_2D, some.depths); gl.activeTexture(gl.TEXTURE0); all();
    gl.useProgram(ready.picture.program); gl.uniform1i(at.stride, 1); gl.bindTexture(gl.TEXTURE_2D, cleared); gl.depthFunc(gl.LESS); gl.depthMask(false); all();   // the triangle lies at 0.5: in front of the marked pixels, behind the rest
    gl.disable(gl.DEPTH_TEST); gl.depthMask(true); gl.activeTexture(gl.TEXTURE1); gl.bindTexture(gl.TEXTURE_2D, null); gl.activeTexture(gl.TEXTURE0);
  }
}
