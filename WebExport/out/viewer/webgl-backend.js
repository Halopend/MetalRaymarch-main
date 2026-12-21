// Threshold web viewer: the three.js drawing code, shared by webgl.js (a page in a
// browser window) and webxr.js (the same page, plus a headset session).
import * as THREE from 'three';

// options.xrCompatible: create the context ready for a WebXR layer, so entering VR
// does not have to convert it (webxr.js).
export async function createWebGL({ $, fail, sceneUniforms }, options = {}) {
  const attributes = { antialias: false, alpha: false, depth: false, stencil: false, powerPreference: 'high-performance' };
  let context;
  if (options.xrCompatible) {
    const canvas = document.createElement('canvas');
    context = canvas.getContext('webgl2', { ...attributes, xrCompatible: true }) || undefined;
    if (context) attributes.canvas = canvas;
  }
  const renderer = new THREE.WebGLRenderer({ ...attributes, context });
  const gl = renderer.getContext();
  renderer.debug.onShaderError = (gl, program, vs, fs) => {
    fail('Shader failed to build.\n\n' + gl.getProgramInfoLog(program) + '\n' + gl.getShaderInfoLog(vs) + '\n' + gl.getShaderInfoLog(fs));
  };

  const vertexShader = `
in vec3 position;
out vec2 vNdc;
out vec2 vUv;
void main() { vNdc = position.xy; vUv = position.xy * 0.5 + 0.5; gl_Position = vec4(position.xy, 0.0, 1.0); }`;

  // One triangle that covers the viewport: no proxy mesh, no diagonal seam.
  const triangle = new THREE.BufferGeometry();
  triangle.setAttribute('position', new THREE.Float32BufferAttribute([-1, -1, 0, 3, -1, 0, -1, 3, 0], 3));
  const postUniforms = { tScene: { value: null }, uTexel: { value: new THREE.Vector2() } };
  const pass = (fragmentId, uniforms) => {
    const material = new THREE.RawShaderMaterial({
      glslVersion: THREE.GLSL3, vertexShader, uniforms, depthTest: false, depthWrite: false,
      fragmentShader: $(fragmentId).textContent });
    const mesh = new THREE.Mesh(triangle, material);
    mesh.frustumCulled = false;
    return mesh;
  };
  const scenePass = pass('scene-fs', sceneUniforms);
  const postPass = pass('post-fs', postUniforms);
  const camera = new THREE.Camera();
  const target = new THREE.WebGLRenderTarget(1, 1, { type: THREE.HalfFloatType, depthBuffer: false,
    minFilter: THREE.LinearFilter, magFilter: THREE.LinearFilter });
  postUniforms.tScene.value = target.texture;
  const pixel = new Uint8Array(4);

  return {
    canvas: renderer.domElement,
    // For webxr.js, which draws the same two passes once per eye.
    parts: { renderer, gl, scenePass, postPass, camera, target, postUniforms },
    draw({ width, height, targetWidth, targetHeight }) {
      const canvas = renderer.domElement;
      if (canvas.width !== width || canvas.height !== height) renderer.setSize(width, height, false);
      if (target.width !== targetWidth || target.height !== targetHeight) target.setSize(targetWidth, targetHeight);
      postUniforms.uTexel.value.set(1 / width, 1 / height);
      renderer.setRenderTarget(target);
      renderer.render(scenePass, camera);
      renderer.setRenderTarget(null);
      renderer.render(postPass, camera);
    },
    // Reading one pixel back makes the driver finish every queued frame.
    finish() { gl.readPixels(0, 0, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, pixel); },
    compile() { renderer.compile(scenePass, camera); },
  };
}
