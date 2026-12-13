// Output pass: the scene target scaled to the canvas, the convolution kernel
// (macBlitFragment), then the sRGB encode the Mac layer applies to its
// linear-light drawable.
precision highp float;
in vec2 vUv;
out vec4 fragColor;
uniform sampler2D tScene;
uniform vec2 uTexel;         // one kernel step, in uv
const int SIZE = @@SIZE@@;
const float WEIGHTS[@@COUNT@@] = float[@@COUNT@@](@@WEIGHTS@@);
const float BLEND = @@BLEND@@;

vec3 encodeSRGB(vec3 c) {
  c = clamp(c, 0.0, 1.0);
  return mix(c * 12.92, 1.055 * pow(c, vec3(1.0 / 2.4)) - 0.055, step(0.0031308, c));
}

void main() {
  vec3 colour = texture(tScene, vUv).rgb;
  if (BLEND > 0.0) {
    int radius = (SIZE - 1) / 2;
    vec3 filtered = vec3(0.0);
    for (int y = -radius; y <= radius; y++) {
      for (int x = -radius; x <= radius; x++) {
        // Kernel rows run top to bottom; uv.y runs bottom to top.
        filtered += texture(tScene, vUv + vec2(float(x), float(-y)) * uTexel).rgb
                  * WEIGHTS[(y + radius) * SIZE + (x + radius)];
      }
    }
    colour = mix(colour, max(filtered, vec3(0.0)), BLEND);
  }
  fragColor = vec4(encodeSRGB(colour), 1.0);
}
