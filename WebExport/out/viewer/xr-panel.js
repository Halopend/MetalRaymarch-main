// The page's control panel, inside a WebXR session. An immersive session hides the
// web page, so webxr.js shows this instead: a panel floating at your lower left that
// mirrors the page's own controls (#panel in core.js). It reads the real buttons,
// checkboxes and sliders, draws them onto a canvas texture, and sends what you do
// back to those inputs as clicks and input/change events, so every control keeps the
// behaviour core.js gives it.
//
// Look at a control and pinch: a button or checkbox acts at once; on a slider, the
// value follows your hand until you let go.
import * as THREE from 'three';

const W = 1024;                    // canvas width in pixels
const ROW = 76, HEAD = 92, SECTION = 52, PAD = 28;
const WIDTH_M = 0.52;              // panel width in metres
// Where it floats in the session's reference space (your head at the start is the origin).
const PLACE = new THREE.Vector3(-0.5, -0.22, -0.85);

export function createXRPanel({ renderer, title, onExit }) {
  const $ = (id) => document.getElementById(id);
  const canvas = document.createElement('canvas');
  canvas.width = W; canvas.height = 256;
  const g = canvas.getContext('2d');
  // three.js allocates a texture's GPU storage once, at its first size, so a canvas
  // that changes height (Hide / Controls) needs a new texture.
  const makeTexture = () => {
    const t = new THREE.CanvasTexture(canvas);
    t.colorSpace = THREE.SRGBColorSpace;
    t.anisotropy = 4;
    return t;
  };
  let texture = makeTexture();
  const material = new THREE.MeshBasicMaterial({ map: texture, transparent: true, depthTest: false, depthWrite: false });
  const mesh = new THREE.Mesh(new THREE.PlaneGeometry(1, 1), material);
  mesh.position.copy(PLACE);
  mesh.lookAt(0, 0, 0);
  mesh.renderOrder = 1;
  const scene = new THREE.Scene();
  scene.add(mesh);
  const camera = new THREE.PerspectiveCamera();
  camera.matrixAutoUpdate = false;
  camera.matrixWorldAutoUpdate = false;
  const raycaster = new THREE.Raycaster();

  let collapsed = false, signature = '', rects = [];

  // The controls to mirror, read from the page each time: skip the ones that make no
  // sense in a headset (audio file picker, render scale, benchmark, folding the page panel).
  const visible = (el) => el && !el.closest('[hidden]');
  function items() {
    const list = [];
    const slider = (id, label) => { const el = $(id); if (visible(el)) list.push({ kind: 'slider', el, label }); };
    const check = (id, label) => { const el = $(id); if (visible(el)) list.push({ kind: 'check', el, label }); };
    list.push({ kind: 'section', label: 'Music' });
    slider('amount', 'Music');
    list.push({ kind: 'section', label: 'View' });
    check('spinOn', 'Auto-rotate');
    slider('spin', 'Rotate');
    check('zoomOn', 'Infinite zoom');
    slider('zoomRate', 'Zoom');
    const formula = [...document.querySelectorAll('#sliders input[type=range]')];
    if (formula.length) list.push({ kind: 'section', label: 'Formula' });
    for (const el of formula) {
      const label = el.parentElement.querySelector('label');
      list.push({ kind: 'slider', el, label: label ? label.textContent : el.id });
    }
    return list;
  }
  const sig = () => collapsed + '|' + ($('play') ? $('play').textContent : '') + '|' +
    (collapsed ? '' : items().map((i) => i.el ? (i.kind === 'check' ? i.el.checked : i.el.value) : i.label).join(','));

  function roundRect(x, y, w, h, r) {
    g.beginPath(); g.roundRect ? g.roundRect(x, y, w, h, r) : g.rect(x, y, w, h);
  }
  function button(x, y, w, label, action, accent) {
    roundRect(x, y, w, 60, 30);
    g.fillStyle = accent ? 'rgba(232, 99, 140, 0.9)' : 'rgba(255, 255, 255, 0.14)'; g.fill();
    g.fillStyle = '#fff'; g.font = '600 28px -apple-system, system-ui, sans-serif';
    g.textAlign = 'center'; g.textBaseline = 'middle';
    g.fillText(label, x + w / 2, y + 31);
    rects.push({ x, y, w, h: 60, action });
  }

  function redraw() {
    const list = collapsed ? [] : items();
    let height = HEAD + PAD;
    for (const i of list) height += i.kind === 'section' ? SECTION : ROW;
    if (canvas.height !== height) {
      canvas.height = height;
      texture.dispose();
      texture = material.map = makeTexture();
      material.needsUpdate = true;
    }
    rects = [];
    g.clearRect(0, 0, W, height);
    roundRect(0, 0, W, height, 36);
    g.fillStyle = 'rgba(22, 22, 28, 0.86)'; g.fill();
    g.strokeStyle = 'rgba(255, 255, 255, 0.22)'; g.lineWidth = 3; g.stroke();

    // Header: title and the main buttons.
    g.fillStyle = '#fff'; g.font = '700 30px -apple-system, system-ui, sans-serif';
    g.textAlign = 'left'; g.textBaseline = 'middle';
    g.fillText(title, PAD, HEAD / 2 + 2, 250);
    const playing = $('play') && $('play').textContent === 'Pause';
    let x = 290;
    button(x, 16, 150, playing ? 'Pause' : 'Play', () => $('play').click(), !playing); x += 162;
    button(x, 16, 150, 'Reset', () => $('reset').click()); x += 162;
    button(x, 16, 190, collapsed ? 'Controls' : 'Hide', () => { collapsed = !collapsed; }); x += 202;
    button(x, 16, W - PAD - x, 'Exit VR', onExit);

    let y = HEAD;
    for (const item of list) {
      if (item.kind === 'section') {
        g.fillStyle = 'rgba(255, 255, 255, 0.5)'; g.font = '600 24px -apple-system, system-ui, sans-serif';
        g.textAlign = 'left'; g.fillText(item.label.toUpperCase(), PAD, y + SECTION / 2 + 6);
        y += SECTION;
        continue;
      }
      const mid = y + ROW / 2;
      g.fillStyle = '#eee'; g.font = '500 28px -apple-system, system-ui, sans-serif';
      g.textAlign = 'left'; g.textBaseline = 'middle';
      if (item.kind === 'check') {
        const on = item.el.checked;
        roundRect(PAD, mid - 20, 40, 40, 10);
        g.fillStyle = on ? 'rgba(232, 99, 140, 0.95)' : 'rgba(255, 255, 255, 0.14)'; g.fill();
        if (on) {
          g.strokeStyle = '#fff'; g.lineWidth = 5; g.beginPath();
          g.moveTo(PAD + 9, mid); g.lineTo(PAD + 17, mid + 9); g.lineTo(PAD + 32, mid - 10); g.stroke();
        }
        g.fillStyle = '#eee'; g.fillText(item.label, PAD + 60, mid + 1);
        const el = item.el;
        rects.push({ x: 0, y, w: W, h: ROW, action: () => { el.checked = !el.checked; el.dispatchEvent(new Event('change', { bubbles: true })); } });
      } else {
        const el = item.el, min = Number(el.min), max = Number(el.max), value = Number(el.value);
        const x0 = 270, x1 = W - 150;
        g.fillText(item.label, PAD, mid + 1, x0 - PAD - 16);
        const t = max > min ? (value - min) / (max - min) : 0;
        roundRect(x0, mid - 6, x1 - x0, 12, 6); g.fillStyle = 'rgba(255, 255, 255, 0.16)'; g.fill();
        roundRect(x0, mid - 6, (x1 - x0) * t, 12, 6); g.fillStyle = 'rgba(232, 99, 140, 0.95)'; g.fill();
        g.beginPath(); g.arc(x0 + (x1 - x0) * t, mid, 18, 0, Math.PI * 2); g.fillStyle = '#fff'; g.fill();
        g.textAlign = 'right'; g.fillStyle = '#ccc'; g.fillText(value.toFixed(2), W - PAD, mid + 1);
        const set = (px) => {
          const u = Math.min(1, Math.max(0, (px - x0) / (x1 - x0)));
          el.value = String(min + u * (max - min));
          el.dispatchEvent(new Event('input', { bubbles: true }));
        };
        // Only the track (and the knob past its ends) takes a pinch: a pinch on the
        // label or the number leaves the value alone, as a click there does on the page.
        rects.push({ x: x0 - 30, y, w: x1 - x0 + 60, h: ROW, drag: set });
      }
      y += ROW;
    }
    mesh.scale.set(WIDTH_M, WIDTH_M * height / W, 1);
    texture.needsUpdate = true;
  }

  // Panel-canvas pixel under a ray in the reference space, or null.
  function pixel(origin, direction) {
    raycaster.ray.origin.copy(origin);
    raycaster.ray.direction.copy(direction).normalize();
    mesh.updateMatrixWorld();
    const hit = raycaster.intersectObject(mesh, false)[0];
    if (!hit || !hit.uv) return null;
    return { x: hit.uv.x * W, y: (1 - hit.uv.y) * canvas.height };
  }
  // A plane hit for an ongoing slider drag, even past the panel's edge.
  const plane = new THREE.Plane(), planeHit = new THREE.Vector3();
  function pixelOnPlane(origin, direction) {
    mesh.updateMatrixWorld();
    const normal = new THREE.Vector3(0, 0, 1).transformDirection(mesh.matrixWorld);
    plane.setFromNormalAndCoplanarPoint(normal, mesh.position);
    raycaster.ray.origin.copy(origin); raycaster.ray.direction.copy(direction).normalize();
    if (!raycaster.ray.intersectPlane(plane, planeHit)) return null;
    const local = mesh.worldToLocal(planeHit.clone());
    return { x: (local.x + 0.5) * W, y: (0.5 - local.y) * canvas.height };
  }

  return {
    // Redraw the texture when a control changed (cheap to check every frame).
    update() {
      const s = sig();
      if (s !== signature) { signature = s; redraw(); }
    },
    // Draw into the eye whose framebuffer and viewport are bound.
    draw(view) {
      camera.projectionMatrix.fromArray(view.projectionMatrix);
      camera.projectionMatrixInverse.copy(camera.projectionMatrix).invert();
      camera.matrixWorld.fromArray(view.transform.matrix);
      camera.matrixWorldInverse.fromArray(view.transform.inverse.matrix);
      renderer.render(scene, camera);
    },
    // A pinch began along this ray. Returns a grab if it landed on the panel (the
    // caller then leaves the model alone), else null.
    press(origin, direction) {
      const p = pixel(origin, direction);
      if (!p) return null;
      const r = rects.find((r) => p.x >= r.x && p.x <= r.x + r.w && p.y >= r.y && p.y <= r.y + r.h);
      if (r && r.action) { r.action(); signature = ''; }
      if (r && r.drag) { r.drag(p.x); signature = ''; return { drag: r.drag }; }
      return {};                                  // on the panel, nothing under it
    },
    // The hand moved during a grab that started on the panel.
    move(grab, origin, direction) {
      if (!grab.drag) return;
      const p = pixelOnPlane(origin, direction);
      if (p) { grab.drag(p.x); signature = ''; }
    },
    get mesh() { return mesh; },
  };
}
