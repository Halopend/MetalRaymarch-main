// One picture of a scene, as the app's camera first sees it. The gallery and tools/capture_stills.mjs use it.
import { Renderer } from './renderer.js?v=';

const HALF = Math.tan(Math.PI / 6);
let canvas, renderer, before = Promise.resolve();

/// - Returns: a JPEG blob. Pictures asked for together are drawn one after another.
export function still(library, entry, width = 640, height = 360) {
  const made = before.then(async () => {
    if (!renderer || renderer.gl.isContextLost()) { canvas = document.createElement('canvas'); const gl = canvas.getContext('webgl2', { antialias: false, alpha: false, depth: false, preserveDrawingBuffer: true }); if (!gl) throw new Error('This browser has no WebGL 2.'); renderer = new Renderer(gl); }
    const ready = await renderer.prepare(await library.scene(entry)), w = HALF * width / height;
    try {
      canvas.width = width; canvas.height = height; const eye = [0, 0, 3];
      renderer.draw(ready, { eye, viewer: eye, right: [1, 0, 0], up: [0, 1, 0], forward: [0, 0, -1], window: [-w, -HALF, 2 * w, 2 * HALF], metre: 1 }, [width, height], { frame: null, x: 0, y: 0, width, height });
      return await new Promise((done, fail) => canvas.toBlob((b) => b ? done(b) : fail(new Error('The picture could not be saved.')), 'image/jpeg', 0.82));
    } finally { renderer.forget(ready); }
  });
  before = made.catch(() => {}); return made;
}
