// Threshold web viewer, WebGPU backend (plain WebGPU; three.js is used by
// core.js for vector maths only). The page holds the WGSL in
// <script id="scene-wgsl"> and <script id="post-wgsl">.
import { run } from './core.js';

run(async ({ $, fail, config, sceneUniforms }) => {
  if (!navigator.gpu) {
    fail('This page needs WebGPU, which this browser does not offer.\n\nIt runs in current Chrome, Edge, Safari 26 and Firefox 141 or later.');
    throw new Error('no WebGPU');
  }
  const adapter = await navigator.gpu.requestAdapter({ powerPreference: 'high-performance' });
  if (!adapter) { fail('WebGPU is present but no GPU adapter is available.'); throw new Error('no adapter'); }
  const device = await adapter.requestDevice();
  device.lost.then((info) => fail('The GPU device was lost: ' + info.message));
  device.addEventListener('uncapturederror', (e) => fail('WebGPU error: ' + e.error.message));

  const canvas = document.createElement('canvas');
  const context = canvas.getContext('webgpu');
  const canvasFormat = navigator.gpu.getPreferredCanvasFormat();
  context.configure({ device, format: canvasFormat, alphaMode: 'opaque' });

  async function shaderModule(id, label) {
    const module = device.createShaderModule({ label, code: $(id).textContent });
    const info = await module.getCompilationInfo();
    const errors = info.messages.filter((m) => m.type === 'error');
    if (errors.length) {
      fail(label + ' shader failed to build.\n\n' + errors.map((m) => `line ${m.lineNum}:${m.linePos}  ${m.message}`).join('\n'));
      throw new Error('shader error');
    }
    return module;
  }
  const SCENE_FORMAT = 'rgba16float';
  const sceneModule = await shaderModule('scene-wgsl', 'Scene');
  const postModule = await shaderModule('post-wgsl', 'Output');
  const pipeline = (module, format) => device.createRenderPipelineAsync({ layout: 'auto',
    vertex: { module, entryPoint: 'vsMain' }, fragment: { module, entryPoint: 'fsMain', targets: [{ format }] },
    primitive: { topology: 'triangle-list' } });
  const [scenePipeline, postPipeline] = await Promise.all([pipeline(sceneModule, SCENE_FORMAT), pipeline(postModule, canvasFormat)]);

  // Same names as the WebGL page, packed into one uniform buffer per frame
  // (layout: struct Uniforms in the scene shader).
  const coxCount = Math.max(1, Object.keys(config.coxSlots).length);
  const sceneData = new Float32Array(32 + 4 * coxCount);
  const sceneBuffer = device.createBuffer({ size: sceneData.byteLength, usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST });
  const postData = new Float32Array(4);
  const postBuffer = device.createBuffer({ size: postData.byteLength, usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST });
  const sceneBindGroup = device.createBindGroup({ layout: scenePipeline.getBindGroupLayout(0),
    entries: [{ binding: 0, resource: { buffer: sceneBuffer } }] });
  const sampler = device.createSampler({ magFilter: 'linear', minFilter: 'linear' });
  let target = null, postBindGroup = null;
  function packUniforms() {
    const u = sceneUniforms, d = sceneData, e = u.uRayBasis.value.elements;   // Matrix3 is column-major
    d.set([...u.uCamPos.value.toArray(), u.uTime.value], 0);
    d.set([e[0], e[1], e[2], u.uConeScale.value], 4);
    d.set([e[3], e[4], e[5], u.uEpsScale.value], 8);
    d.set([e[6], e[7], e[8], u.uMaxDist.value], 12);
    d.set([u.uTargetSize.value.x, u.uTargetSize.value.y, u.uBubbleR.value, u.uBubbleK.value], 16);
    d[20] = u.uGradOffset.value;
    for (let i = 0; i < 8; i++) d[24 + i] = u.uFp.value[i] ?? 0;
    for (const [slot, k] of Object.entries(config.coxSlots)) d.set([u['uCox' + slot].value.x, u['uCox' + slot].value.y], 32 + 4 * k);
    device.queue.writeBuffer(sceneBuffer, 0, sceneData);
  }

  return {
    canvas,
    draw({ width, height, targetWidth, targetHeight }) {
      if (canvas.width !== width || canvas.height !== height) { canvas.width = width; canvas.height = height; }
      if (!target || target.width !== targetWidth || target.height !== targetHeight) {
        if (target) target.destroy();
        target = device.createTexture({ size: [targetWidth, targetHeight], format: SCENE_FORMAT,
          usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.TEXTURE_BINDING });
        postBindGroup = device.createBindGroup({ layout: postPipeline.getBindGroupLayout(0), entries: [
          { binding: 0, resource: target.createView() }, { binding: 1, resource: sampler },
          { binding: 2, resource: { buffer: postBuffer } }] });
      }
      packUniforms();
      postData.set([1 / width, 1 / height, 0, 0]);
      device.queue.writeBuffer(postBuffer, 0, postData);
      const encoder = device.createCommandEncoder();
      const pass = (view, pipe, group) => {
        const p = encoder.beginRenderPass({ colorAttachments: [{ view, loadOp: 'clear', storeOp: 'store', clearValue: [0, 0, 0, 1] }] });
        p.setPipeline(pipe); p.setBindGroup(0, group); p.draw(3); p.end();
      };
      pass(target.createView(), scenePipeline, sceneBindGroup);
      pass(context.getCurrentTexture().createView(), postPipeline, postBindGroup);
      device.queue.submit([encoder.finish()]);
    },
    finish() { return device.queue.onSubmittedWorkDone(); },
  };
});
