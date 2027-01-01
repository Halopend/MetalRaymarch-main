// Turns the page's GLSL fragment shaders into WGSL, the shader language of WebGPU.
//
// The translating is done by naga, the wgpu project's shader translator, built as glsl-to-wgsl.wasm from
// WebExport/tools/glsl-to-wgsl. It reads the Vulkan kind of GLSL, where loose numbers sit together in one block
// and a picture and the way to read it are two things. This file rewrites those few lines first.

import { bounded } from './loops.js?v=';

const SIZES = { float: [4, 4], int: [4, 4], uint: [4, 4], vec2: [8, 8], vec3: [16, 12], vec4: [16, 16], ivec2: [8, 8] };   // how each kind lines up, and its bytes
let ready = null;

/// Loads the translator once. `bytes` is the module itself where there is no address to fetch it from.
export function open(bytes) {
  return ready ??= (async () => {
    const module = bytes ? await WebAssembly.instantiate(bytes, {}) : await WebAssembly.instantiateStreaming(fetch(new URL(`./glsl-to-wgsl.wasm${new URL(import.meta.url).search}`, import.meta.url)), {});
    return module.instance.exports;
  })();
}

/// - Parameter glsl: a fragment shader as shader.js writes it, GLSL ES 3.00 with at most one picture to read.
/// - Returns: { code, fields, bytes, picture }: the WGSL, where each loose number is in the block (`{ name: { offset, kind } }`),
///   the block's length, and the name of the picture it reads, if any. The block is at binding 0, the picture at 1 and its sampler at 2.
export async function translate(glsl) {
  const naga = await open(), fields = {}, lines = []; let offset = 0, picture = null;
  let source = glsl.replace(/^#version 300 es/, '').replace(/\bprecision\s+\w+\s+\w+\s*;/g, '');
  source = source.replace(/\buniform\s+(float|int|uint|i?vec[234])\s+([^;]+);/g, (whole, kind, names) => {
    const [align, size] = SIZES[kind] ?? []; if (!align) throw new Error(`The translator has no room for a loose ${kind}.`);
    for (const one of names.split(',')) { const [, name, many] = /^\s*(\w+)(?:\[(\d+)\])?\s*$/.exec(one); if (many && kind !== 'vec4') throw new Error(`The translator has no room for a list of ${kind}.`); offset = Math.ceil(offset / align) * align; fields[name] = { offset, kind }; offset += size * (many ?? 1); }
    lines.push(`${kind} ${names};`); return '';
  });
  source = source.replace(/\buniform\s+sampler2D\s+(\w+)\s*;/g, (whole, name) => {
    if (picture) throw new Error('The translator takes one picture a shader.'); picture = name;
    return `layout(set = 0, binding = 1) uniform texture2D ${name}_texture; layout(set = 0, binding = 2) uniform sampler ${name}_sampler;\n#define ${name} sampler2D(${name}_texture, ${name}_sampler)\n`;
  });
  if (!lines.length) { lines.push('float unused;'); offset = 4; }
  const text = new TextEncoder().encode(`#version 450\nlayout(set = 0, binding = 0) uniform Loose { ${lines.join(' ')} };\n${source}`);
  const at = naga.room(text.length); new Uint8Array(naga.memory.buffer, at, text.length).set(text);
  const isMade = naga.translate(at, text.length), code = new TextDecoder().decode(new Uint8Array(naga.memory.buffer, naga.answer(), naga.answer_length()));
  if (!isMade) throw new Error(`The scene's shader does not translate to WGSL: ${code.trim().slice(0, 900)}`);
  return { code: bounded(code), fields, bytes: Math.ceil(offset / 16) * 16, picture };
}
