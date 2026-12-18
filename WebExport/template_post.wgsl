// Output pass: the scene target scaled to the canvas, the convolution kernel
// (macBlitFragment), then the sRGB encode the Mac layer applies to its
// linear-light drawable. WGSL port of template_post.frag.
struct PostUniforms { texel: vec2f, pad: vec2f }   // one kernel step, in uv
@group(0) @binding(0) var tScene: texture_2d<f32>;
@group(0) @binding(1) var sScene: sampler;
@group(0) @binding(2) var<uniform> post: PostUniforms;

struct VSOut { @builtin(position) pos: vec4f, @location(0) uv: vec2f }

@vertex fn vsMain(@builtin(vertex_index) vi: u32) -> VSOut {
  var corners = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0));
  var o: VSOut;
  o.pos = vec4f(corners[vi], 0.0, 1.0);
  o.uv = vec2f(corners[vi].x * 0.5 + 0.5, 0.5 - corners[vi].y * 0.5);   // WebGPU uv runs top to bottom
  return o;
}

const SIZE: i32 = @@SIZE@@;
const RADIUS: i32 = (SIZE - 1) / 2;
var<private> WEIGHTS: array<f32, @@COUNT@@> = array<f32, @@COUNT@@>(@@WEIGHTS@@);
const BLEND: f32 = @@BLEND@@;

fn encodeSRGB(cIn: vec3f) -> vec3f {
  let c = clamp(cIn, vec3f(0.0), vec3f(1.0));
  return mix(c * 12.92, 1.055 * pow(c, vec3f(1.0 / 2.4)) - 0.055, step(vec3f(0.0031308), c));
}

@fragment fn fsMain(v: VSOut) -> @location(0) vec4f {
  var colour = textureSampleLevel(tScene, sScene, v.uv, 0.0).rgb;
  if (BLEND > 0.0) {
    var filtered = vec3f(0.0);
    for (var y = -RADIUS; y <= RADIUS; y++) {
      for (var x = -RADIUS; x <= RADIUS; x++) {
        // Kernel rows run top to bottom, and so does uv.y here.
        filtered += textureSampleLevel(tScene, sScene, v.uv + vec2f(f32(x), f32(y)) * post.texel, 0.0).rgb
                  * WEIGHTS[(y + RADIUS) * SIZE + (x + RADIUS)];
      }
    }
    colour = mix(colour, max(filtered, vec3f(0.0)), BLEND);
  }
  return vec4f(encodeSRGB(colour), 1.0);
}
