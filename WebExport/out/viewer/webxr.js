// Threshold web viewer, WebXR variant: the WebGL page (webgl.js) plus an
// "Enter VR" button that opens an immersive-vr session (Apple Vision Pro Safari,
// Quest Browser, desktop Chrome with a headset).
//
// In the session the scene is raymarched once per eye, straight from that eye's
// pose and off-axis projection, into a reduced-size target, and the post pass
// upscales it into the XR layer. The model sits where the app's camera would see
// it: your head at the start of the session is the app's camera, (0, 0, 3), and
// one metre is ?units= model-view units (default 1, so the model is about 3 m away).
//
// In the headset: pinch and drag to turn the model; pinch with both hands and pull
// apart / together to move into / out of it. Auto-rotate pauses while you hold it.
//
// Query parameters, besides core.js's: ?units=1, ?xrscale=0.3 (render scale per eye,
// adapted to hold the headset's frame rate unless ?xrscale is given), ?xrfb=1
// (XR framebuffer scale factor; below 1 is cheaper still), ?xrtest (no fractal: paint
// the left eye red and the right eye green, to check that drawing reaches the headset).
//
// Diagnostics: an error while drawing paints that eye red, and after the session ends
// the page shows what happened (frames, poses, viewports, errors).
//
// WebXR needs a secure context: open the page over https (or localhost).
import { run } from './core.js';
import { createWebGL } from './webgl-backend.js';

run(async (ctx) => {
  const backend = await createWebGL(ctx, { xrCompatible: true });
  const { renderer, gl, scenePass, postPass, camera, target, postUniforms } = backend.parts;
  const { xr } = ctx;
  const query = new URLSearchParams(location.search);
  const fixedScale = Number(query.get('xrscale')) || 0;
  const maxScale = fixedScale || 0.6;
  // Start low: a headset eye is several times a window's pixels, and the scale climbs
  // once frames come in on time.
  xr.renderScale = fixedScale || 0.3;
  const framebufferScale = Number(query.get('xrfb')) || 1;
  const testPattern = query.has('xrtest');

  // ── Diagnostics, shown on the page after a session ──────────────────────
  let diag = null;
  const note = (text) => { if (diag && diag.notes.length < 12 && !diag.notes.includes(text)) diag.notes.push(text); console.warn('[xr]', text); };
  gl.canvas.addEventListener('webglcontextlost', () => note('WebGL context lost'));
  gl.canvas.addEventListener('webglcontextrestored', () => note('WebGL context restored'));
  const report = document.createElement('pre');
  report.id = 'xr-report';
  Object.assign(report.style, {
    position: 'fixed', left: '50%', bottom: '80px', transform: 'translateX(-50%)', zIndex: 20, margin: 0,
    maxWidth: '90vw', whiteSpace: 'pre-wrap', padding: '10px 14px', font: '12px/1.4 ui-monospace, monospace',
    color: '#ddd', background: 'rgba(20, 20, 24, 0.9)', border: '1px solid rgba(255,255,255,0.2)', borderRadius: '10px',
    display: 'none', userSelect: 'text', webkitUserSelect: 'text',
  });
  document.body.append(report);
  function showReport() {
    if (!diag) return;
    const d = diag;
    report.textContent = `VR session report (select to copy)\n` +
      `frames ${d.frames}, with pose ${d.posed}, views ${d.views}, eyes drawn ${d.drawn}\n` +
      `space ${d.space}, layer ${d.layer}, viewports ${d.viewports}\n` +
      `render scale ${xr.renderScale.toFixed(2)}, avg frame ${d.ms.toFixed(1)} ms, frameRate ${d.frameRate}\n` +
      `GL errors ${d.glErrors.join(', ') || 'none'}\n` +
      (d.notes.length ? d.notes.join('\n') : 'no errors');
    report.style.display = 'block';
    window.__xrReport = report.textContent;
  }

  // Fill one eye's part of the layer with a colour, bypassing three.js.
  function paint(layer, vp, r, g, b) {
    gl.bindFramebuffer(gl.FRAMEBUFFER, layer.framebuffer);
    gl.viewport(vp.x, vp.y, vp.width, vp.height);
    gl.enable(gl.SCISSOR_TEST);
    gl.scissor(vp.x, vp.y, vp.width, vp.height);
    gl.clearColor(r, g, b, 1);
    gl.clear(gl.COLOR_BUFFER_BIT);
    gl.disable(gl.SCISSOR_TEST);
    renderer.resetState();
  }

  // The button sits bottom centre, above the canvas, in every mode but ?embed.
  const button = document.createElement('button');
  button.id = 'xr-enter';
  button.type = 'button';
  button.textContent = 'Checking for VR…';
  button.disabled = true;
  Object.assign(button.style, {
    position: 'fixed', left: '50%', bottom: '24px', transform: 'translateX(-50%)', zIndex: 20,
    padding: '12px 22px', font: '600 15px/1 -apple-system, system-ui, sans-serif', color: '#fff',
    background: 'rgba(30, 30, 34, 0.82)', border: '1px solid rgba(255, 255, 255, 0.28)', borderRadius: '999px',
    backdropFilter: 'blur(12px)', webkitBackdropFilter: 'blur(12px)', cursor: 'pointer',
  });
  document.body.append(button);
  const unavailable = (why) => { button.textContent = why; button.disabled = true; button.style.cursor = 'default'; };

  if (!window.isSecureContext) unavailable('VR needs https');
  else if (!navigator.xr) unavailable('This browser has no WebXR');
  else {
    navigator.xr.isSessionSupported('immersive-vr').then((ok) => {
      if (!ok) return unavailable('No VR headset found');
      button.textContent = 'Enter VR'; button.disabled = false;
    }, () => unavailable('No VR headset found'));
  }

  let session = null, starting = false;
  button.addEventListener('click', () => {
    if (session) { session.end(); return; }
    if (starting) return;                        // a second pinch while the first request is pending
    starting = true; button.disabled = true;
    enter().catch((error) => {
      // A declined permission prompt or a failed start can be retried.
      console.error(error);
      note('Could not start: ' + (error && (error.name + ': ' + error.message) || error));
      showReport();
      button.textContent = 'Could not start VR. Try again';
    }).finally(() => { starting = false; button.disabled = false; });
  });

  async function enter() {
    diag = { frames: 0, posed: 0, views: 0, drawn: 0, space: '-', layer: '-', viewports: '-', ms: 0,
             frameRate: '-', glErrors: [], notes: [] };
    report.style.display = 'none';
    const s = await navigator.xr.requestSession('immersive-vr', { optionalFeatures: ['local'] });
    try {
      await gl.makeXRCompatible();
      // The browser's default layer (antialiased, with depth): the configuration the
      // three.js VR examples use, and the best-trodden path on every headset.
      const layer = new XRWebGLLayer(s, gl, { framebufferScaleFactor: framebufferScale });
      s.updateRenderState({ baseLayer: layer, depthNear: 0.05, depthFar: 1000 });
      diag.layer = `${layer.framebufferWidth}×${layer.framebufferHeight}` + (layer.framebuffer ? '' : ' (no framebuffer)');
      diag.frameRate = s.frameRate || 'unreported';
      let space;
      try { space = await s.requestReferenceSpace('local'); diag.space = 'local'; }
      catch (error) { note("'local' space refused, using 'viewer'"); space = await s.requestReferenceSpace('viewer'); diag.space = 'viewer'; }
      session = s;
      button.textContent = 'Exit VR';
      xr.enter();
      startLoop(s, layer, space);
    } catch (error) {
      s.end().catch(() => {});
      throw error;
    }
    s.addEventListener('end', () => {
      session = null; holds.clear(); lastSpread = 0;
      xr.holding = false;
      button.textContent = 'Enter VR';
      renderer.resetState();
      xr.exit();
      showReport();
    });
    // Pinch (visionOS transient-pointer) or a controller trigger: grab the model.
    s.addEventListener('selectstart', (e) => holds.set(e.inputSource, null));
    s.addEventListener('selectend', (e) => holds.delete(e.inputSource));
    s.addEventListener('inputsourceschange', (e) => { for (const source of e.removed) holds.delete(source); });
  }

  // inputSource → its last position in the reference space (null until the first pose).
  const holds = new Map();
  let lastSpread = 0;
  function handleInput(frame, space) {
    const now = [];
    for (const [source, previous] of holds) {
      const pose = frame.getPose(source.gripSpace || source.targetRaySpace, space);
      if (!pose) continue;
      const p = pose.transform.position;
      now.push({ source, previous, p: { x: p.x, y: p.y, z: p.z } });
    }
    xr.holding = holds.size > 0;
    if (now.length === 1) {
      const { previous, p } = now[0];
      // Drag sideways to turn it about its vertical axis, up/down to tip it; ~3 rad a metre.
      if (previous) xr.rotate((p.x - previous.x) * 3, -(p.y - previous.y) * 3);
      lastSpread = 0;
    } else if (now.length >= 2) {
      const [a, b] = now;
      const spread = Math.hypot(a.p.x - b.p.x, a.p.y - b.p.y, a.p.z - b.p.z);
      if (lastSpread > 0 && spread > 0) xr.zoom(spread / lastSpread);
      lastSpread = spread;
    } else lastSpread = 0;
    for (const { source, p } of now) holds.set(source, p);
  }

  function startLoop(s, layer, space) {
    let last = 0, smoothedMs = 1000 / 90, frames = 0;
    const onFrame = (time, frame) => {
      if (session !== s) return;
      s.requestAnimationFrame(onFrame);
      diag.frames++;
      const pose = frame.getViewerPose(space);
      const dt = last ? Math.min(0.1, Math.max(0, (time - last) / 1000)) : 0;
      if (last) {
        smoothedMs += ((time - last) - smoothedMs) * 0.1;
        diag.ms = smoothedMs;
      }
      last = time;
      if (!pose) return;
      diag.posed++;
      diag.views = pose.views.length;
      try { handleInput(frame, space); xr.advance(dt); }
      catch (error) { note('Animation step failed: ' + (error && error.message || error)); }

      // One clear of the whole layer (colour and depth) a frame; the eyes then draw
      // without clearing, since a clear ignores the viewport.
      gl.bindFramebuffer(gl.FRAMEBUFFER, layer.framebuffer);
      gl.clearColor(0, 0, 0, 1);
      gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);
      renderer.resetState();

      const viewports = [];
      for (const view of pose.views) {
        const vp = layer.getViewport(view);
        if (!vp || !vp.width || !vp.height) continue;
        viewports.push(`${view.eye}:${vp.x},${vp.y} ${vp.width}×${vp.height}`);
        if (testPattern) { paint(layer, vp, view.eye === 'right' ? 0 : 1, view.eye === 'right' ? 1 : 0, 0); diag.drawn++; continue; }
        try { drawEye(layer, view, vp); diag.drawn++; }
        catch (error) {
          note('Drawing an eye failed: ' + (error && (error.stack || error.message) || error));
          try { paint(layer, vp, 0.8, 0, 0); } catch {}
        }
      }
      diag.viewports = viewports.join(' | ') || 'none';
      if (diag.frames % 60 === 1) {
        const error = gl.getError();
        if (error && diag.glErrors.length < 6) diag.glErrors.push('0x' + error.toString(16));
      }
      return afterFrame();
    };
    function drawEye(layer, view, vp) {
      const size = xr.eye(view, vp.width, vp.height);
      if (target.width !== size.targetWidth || target.height !== size.targetHeight) target.setSize(size.targetWidth, size.targetHeight);
      postUniforms.uTexel.value.set(1 / vp.width, 1 / vp.height);
      renderer.setRenderTarget(target);
      renderer.render(scenePass, camera);
      // The post pass draws into this eye's part of the XR layer. three.js does not
      // know that framebuffer, so bind it by hand and drop three's cached GL state after.
      // No auto-clear: a clear ignores the viewport and would wipe the other eye.
      renderer.setRenderTarget(null);
      gl.bindFramebuffer(gl.FRAMEBUFFER, layer.framebuffer);
      gl.viewport(vp.x, vp.y, vp.width, vp.height);
      renderer.autoClear = false;
      renderer.render(postPass, camera);
      renderer.autoClear = true;
      renderer.resetState();
    }
    function afterFrame() {
      // Hold the headset's frame rate by trading render scale.
      if (!fixedScale && ++frames % 30 === 0 && frames > 60) {
        // The display period: the session's frame rate where the browser reports it, else 90 Hz (Vision Pro).
        const period = 1000 / (s.frameRate || 90);
        if (smoothedMs > period * 1.2 && xr.renderScale > 0.2) xr.renderScale = Math.max(0.2, xr.renderScale - 0.04);
        else if (smoothedMs < period * 1.05 && xr.renderScale < maxScale) xr.renderScale = Math.min(maxScale, xr.renderScale + 0.02);
      }
    }
    s.requestAnimationFrame(onFrame);
  }

  return backend;
});
