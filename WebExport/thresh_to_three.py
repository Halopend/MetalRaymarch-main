#!/usr/bin/env python3
"""Export a Threshold scene (.thresh) to a standalone three.js page.

Prototype. The exporter does what the Metal renderer does with function
constants and baked uniforms, but at export time: it reads the scene, runs the
CPU-side precompute (UniformsBuilder / RenderPrecompute / SpaceWarpStackPacker),
and writes a GLSL ES 3.00 fragment shader that contains only the code this
scene uses, with every frame-constant value written in as a literal.

Usage:  python3 thresh_to_three.py SCENE.thresh [-o out/Scene.html]

Covered so far (enough for Crash Course and its siblings):
  formula   kleinian
  warps     5 Sphere Inversion, 10 Scale Repeat (with infinite zoom), 11 Coxeter (all five mirror layouts), 14 Tiling, 16 Offset Fold
  shading   bundled "Simple" surface effect, gradient mapping modes 0/1/5
  motion    the scene's music mappings (formula params, bubble radius, colour
            offset, Coxeter source angle), driven by a built-in beat or an audio file
  post      fog, ray glow, the grading chain of PostEffectsWithScheme,
            convolution up to 5x5 (sum), sRGB output
Anything else stops the export with a list of what is missing.
"""
import argparse, gzip, json, math, os, shutil, sys

HERE = os.path.dirname(os.path.abspath(__file__))
SITE = os.path.join(HERE, 'out')
# The shared viewer (panel, music engine, controls, drawing). Pages load it by
# relative URL; it lives in the published site so a change there reaches every page.
VIEWER = os.path.join(SITE, 'viewer')


def viewer_href(out):
    """Relative URL from the page at `out` to the viewer folder. A page written
    outside out/ gets its own copy of the viewer beside it."""
    page_dir = os.path.dirname(os.path.abspath(out))
    if os.path.commonpath([page_dir, SITE]) != SITE:
        shutil.copytree(VIEWER, os.path.join(page_dir, 'viewer'), dirs_exist_ok=True)
        return 'viewer/'
    return os.path.relpath(VIEWER, page_dir).replace(os.sep, '/') + '/'


def config_json(config):
    """The config as JSON that is safe inside a <script> element."""
    return json.dumps(config).replace('</', '<\\/')


def xr_variant(html):
    """The same page on the WebXR backend (out/viewer/webxr.js): an Enter VR
    button that draws the scene once per eye in a headset."""
    assert html.count('@@VIEWER@@webgl.js') == 1
    return (html.replace('@@VIEWER@@webgl.js', '@@VIEWER@@webxr.js')
                .replace(' · Threshold</title>', ' (VR) · Threshold</title>', 1))


def write_page(html, out):
    os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
    html = html.replace('@@VIEWER@@', viewer_href(out))
    open(out, 'w').write(html)
    return html


def f(x):
    """GLSL float literal."""
    s = repr(float(x))
    if 'e' in s or 'inf' in s or 'nan' in s:
        s = '%.9g' % float(x)
    if '.' not in s and 'e' not in s:
        s += '.0'
    return s


def v3(v):
    return 'vec3(%s, %s, %s)' % (f(v[0]), f(v[1]), f(v[2]))


def load_scene(path):
    raw = open(path, 'rb').read()
    if raw[:2] == b'\x1f\x8b':
        raw = gzip.decompress(raw)
    return json.loads(raw)


# ── Space-warp packing: mirrors precomputedGPUOp / coxeterMirrors in
#    Parameters/SpaceWarpStackModel.swift ───────────────────────────────────
LATE_AXIS_DEFAULT = {5: (0.0, 0.0, 0.0)}   # kinds whose axis lives in controlAxis


def coxeter_mirrors(p, q, size):
    size = max(size, 0.01)
    sp, cp, cq = math.sin(math.pi / p), math.cos(math.pi / p), math.cos(math.pi / q)
    excess = 1 / p + 1 / q - 0.5
    if excess > 1e-4:
        a = -cq / sp
        return dict(p1=-cp, p2=sp, ax=a, ay=math.sqrt(max(1 - a * a, 0)))
    if excess > -1e-4:
        return dict(p1=-cp, p2=sp, ax=size, ay=0.0)
    den = math.sqrt(cq * cq - sp * sp)
    return dict(p1=-cp, p2=sp, ax=size * cq / den, ay=-size * sp / den)


def coxeter_honeycomb(p, q, r, size):
    if not (r >= 3 and p >= 3 and q >= 3 and 1 / p + 1 / q - 0.5 > 1e-4):
        return None
    size = max(size, 0.01)
    sp, cp = math.sin(math.pi / p), math.cos(math.pi / p)
    a = -math.cos(math.pi / q) / sp
    b = math.sqrt(max(1 - a * a, 0))
    cr = math.cos(math.pi / r)
    if b > cr + 1e-4:
        return None
    if b > cr - 1e-4:
        return dict(p1=-cp, p2=a, ax=size, ay=0.0)
    d = 1 / math.sqrt(1 - (b * b) / (cr * cr))
    return dict(p1=-cp, p2=a, ax=size * d, ay=size * b * d / cr)


def emit_coxeter(i, op, live=False):
    t = min(max(op['strength'], 0.0), 1.0)
    p = max(round(op['p1']), 2)
    q = max(round(op.get('p2', 0)), 2)
    axis = op['axis']
    r = max(round(axis[0]), 0)
    size = axis[1] if axis[1] > 0 else 1.0
    m = coxeter_honeycomb(p, q, r, size) or coxeter_mirrors(p, q, size)
    angle = axis[2]
    rot = live or abs(angle) > 1e-6
    c, s = math.cos(angle), math.sin(angle)
    if live:                                          # music drives the source angle
        f_c, f_s, f_ns = 'uCox%d.x' % i, 'uCox%d.y' % i, '(-uCox%d.y)' % i
    else:
        f_c, f_s, f_ns = f(c), f(s), f(-s)
    L = (['uniform vec2 uCox%d;   // cos, sin of the source angle' % i] if live else []) + ['// Coxeter fold [%d,%d%s], size %s (warpCoxeterFold)' % (p, q, ',%d' % r if m['p2'] < 0 else '', f(size)),
         'vec3 coxeter%d(vec3 p, out float deScale) {' % i,
         '  deScale = 1.0;']
    L.append('  vec3 q = vec3(%s * p.x - %s * p.z, p.y, %s * p.x + %s * p.z);' % (f_c, f_s, f_s, f_c) if rot else '  vec3 q = p;')
    fold0 = 'if (q.x < 0.0) { q.x = -q.x; folded = true; }'
    fold = lambda n: 'd = dot(q, %s); if (d < 0.0) { q -= 2.0 * d * %s; folded = true; }' % (n, n)
    sphere = ('rel = q - centre; d = dot(rel, rel); if (d < R2) { float k = R2 / max(d, 1e-12); '
              'q = centre + rel * k; stretch *= k; folded = true; }')
    body, passes, stretch = [fold0, fold('n1')], 16, False
    if m['p2'] < 0:                                   # rank-4 honeycomb
        L.append('  const vec3 n1 = %s;' % v3((m['p1'], math.sqrt(max(1 - m['p1'] ** 2, 0)), 0)))
        L.append('  const vec3 n2 = %s;' % v3((0, m['p2'], math.sqrt(max(1 - m['p2'] ** 2, 0)))))
        body.append(fold('n2')); passes = 64
        if m['ay'] > 0:
            L.append('  const vec3 centre = %s; const float R2 = %s;' % (v3((0, 0, m['ax'])), f(m['ay'] ** 2)))
            body.append(sphere); stretch = True
        else:
            body.append('if (q.z > %s) { q.z = %s - q.z; folded = true; }' % (f(m['ax']), f(2 * m['ax'])))
    else:
        L.append('  const vec3 n1 = %s;' % v3((m['p1'], m['p2'], 0)))
        if m['ay'] > 0:                               # spherical
            L.append('  const vec3 n2 = %s;' % v3((0, m['ax'], m['ay'])))
            body.append(fold('n2')); passes = 16
        elif m['ay'] == 0:                            # Euclidean
            body.append('if (q.y > %s) { q.y = %s - q.y; folded = true; }' % (f(m['ax']), f(2 * m['ax']))); passes = 64
        else:                                         # hyperbolic
            L.append('  const vec3 centre = %s; const float R2 = %s;' % (v3((0, m['ax'], 0)), f(m['ay'] ** 2)))
            body.append(sphere); passes = 48; stretch = True
    L.append('  float d; vec3 rel; float stretch = 1.0;')
    L.append('  for (int i = 0; i < %d; i++) {' % passes)
    L.append('    bool folded = false;')
    L += ['    ' + b for b in body]
    L.append('    if (!folded) break;')
    L.append('  }')
    if stretch:
        L.append('  deScale = max(mix(1.0, stretch, %s), 1e-3);' % f(t))
    if rot:
        L.append('  q = vec3(%s * q.x + %s * q.z, q.y, %s * q.x + %s * q.z);' % (f_c, f_s, f_ns, f_c))
    L.append('  return mix(p, q, %s);' % f(t))
    L.append('}')
    call = '  { float s; p = coxeter%d(p, s); ds *= s; }' % i
    return '\n'.join(L), call


def emit_inversion(i, op, live=False):
    t = min(max(op['strength'], 0.0), 1.0)
    centre = op.get('controlAxis') or LATE_AXIS_DEFAULT[5]
    r = max(op['p1'], 0.05)
    call = ('  { // Sphere Inversion (transformRadialWarpOp, kind 5)\n'
            '    const vec3 c = %s; vec3 rel = p - c;\n'
            '    float b = mix(1.0, clamp(%s / max(dot(rel, rel), 1e-6), 0.05, 20.0), %s);\n'
            '    p = c + rel * b; ds *= max(b, 1e-3); }') % (v3(centre), f(r * r), f(t))
    return '', call


def emit_offset_fold(i, op, live=False):
    t = min(max(op['strength'], 0.0), 1.0)
    return '', '  p = mix(p, abs(p + %s), %s);   // Offset Fold' % (v3(op['axis']), f(t))


def emit_tiling(i, op, live=False):
    t = min(max(op['strength'], 0.0), 1.0)
    size = max(op['p1'], 0.05)
    prop = op.get('controlAxis') or (1.0, 1.0, 1.0)          # late-control axis: per-axis proportion
    edge = [0.0 if x < 0.05 else max(size * x, 0.05) for x in prop]
    mirror = op.get('control2', 0) > 0.5
    L = ['  { // Tiling (warpTiling): cell edge per axis, 0 = that axis does not repeat',
         '    const vec3 s = %s; vec3 u = p / max(s, vec3(1e-6));' % v3(edge),
         '    vec3 cell = sign(u) * floor(abs(u) + 0.5);       // round half away from zero, as Metal does',
         '    vec3 q = p - s * cell;']
    if mirror:
        L.append('    q = mix(q, -q, step(0.5, mod(abs(cell), 2.0)) * step(1e-9, s));   // mirror cells')
    L.append('    p = mix(p, q, %s); }' % f(t))
    return '', '\n'.join(L)


def emit_scale_repeat(i, op, live=False):
    """Scale Repeat (warpScaleRepeat): log-radial Droste. `live` means infinite
    zoom drives the phase from the page (uniform uZoomPhase)."""
    t = min(max(op['strength'], 0.0), 1.0)
    log_s = math.log(max(op['p1'], 1.1))
    # Initial Radius: a late-control axis component, 1 in scenes saved before it.
    base = (op.get('controlAxis') or (1.0, 0.0, 0.0))[0]
    base = max(base, 0.01) if base > 0 else 1.0
    phase = 'uZoomPhase' if live else f(op.get('p2', 0) - math.floor(op.get('p2', 0)))
    helper = 'uniform float uZoomPhase;   // infinite zoom: fraction of one octave' if live else ''
    call = ('  { // Scale Repeat (warpScaleRepeat, kind 10), scale %s\n'
            '    float r = length(p);\n'
            '    if (r >= 1e-10) {\n'
            '      const float LOG_S = %s;\n'
            '      float octave = floor(log(r / %s) / LOG_S - %s);\n'
            '      float k = exp(-(octave + %s) * LOG_S);   // uniform scale within an octave\n'
            '      ds *= max(mix(1.0, k, %s), 1e-3);\n'
            '      p = mix(p, p * k, %s);\n'
            '    } }') % (f(max(op['p1'], 1.1)), f(log_s), f(base), phase, phase, f(t), f(t))
    return helper, call


def leading_repeat(all_ops):
    """RenderSettings.leadingRepeatSlot: the first live transform, if it is an ungrouped repeat."""
    for i, o in enumerate(all_ops):
        if warp_is_enabled(o) and warp_is_active(o):
            return i if o['type'] in (10, 23) and not o.get('groupID') else None
    return None


WARPS = {5: emit_inversion, 10: emit_scale_repeat, 11: emit_coxeter, 14: emit_tiling, 16: emit_offset_fold}
WARP_NAMES = {0: 'Twist', 1: 'Bend', 2: 'Mirror Fold', 3: 'Box Fold', 4: 'Sphere Fold', 6: 'Kaleidoscope',
              7: 'Ripple', 8: 'Tube Fold', 9: 'Shells', 10: 'Scale Repeat', 12: 'Plane Fold', 13: 'Menger Fold',
              14: 'Tiling', 15: 'Scale', 17: 'Mandelbox Step', 18: 'Icosahedral Cut', 19: 'Compression Shells',
              20: 'Rotate', 21: 'Move', 22: 'Vortex', 23: 'Spiral Repeat', 24: 'Julia Step',
              25: 'Pinch & Bulge', 26: 'Helical Repeat', 27: 'Mandelbulb Step',
              28: 'Ring Wrap', 29: '4D Rotate', 30: 'Möbius'}


def warp_is_enabled(op):
    return op.get('isEnabled', True) and (not op.get('groupID') or op.get('groupEnabled') is not False)


def warp_is_active(op):
    # Mirror SpaceWarpStackSimplifier. A reversed turn or a straight stack of
    # copies must still reach the unsupported-transform check below.
    kind, amount = op['type'], op['strength']
    if kind in (15, 17, 23, 26):
        return True
    if kind in (20, 22, 25, 29):
        return amount != 0
    if kind == 24:
        return amount >= 0.5
    if kind == 30:
        # A combined step keeps its numbers under 'mobius' and zeroes the rest.
        return op.get('mobius') is not None or amount != 0 or op.get('p2', 0) != 0
    return amount > 0

# ── Formulas ───────────────────────────────────────────────────────────────
# min(max()) rather than clamp(): scenes author Mins > Maxs on some axes, where
# GLSL's clamp is undefined. Metal evaluates it as min(max(x, lo), hi).
KLEINIAN = '''
#define KLEIN_FOLD(q) { q.xyz = min(max(q.xyz, mins), maxs) * 2.0 - q.xyz; \\
    q *= max(sphFold / max(dot(q.xyz, q.xyz), 1e-6), 1.0); }
float kleinTail(vec4 q) {
  float rxy2 = dot(q.xy, q.xy);
  float rxy = sqrt(rxy2);
  float invLen = inversesqrt(max(q.z * q.z + rxy2, 1e-12));
  return 0.7 * max(rxy - uFp[7], rxy * q.z * invLen) / max(q.w, 1e-6);
}
float deFull(vec3 pos) {
  vec3 mins = vec3(uFp[0], uFp[1], uFp[2]), maxs = vec3(uFp[4], uFp[5], uFp[6]); float sphFold = uFp[3];
  vec4 q = vec4(pos, 1.0);
  for (int i = 0; i < ITERATIONS; i++) KLEIN_FOLD(q)
  return kleinTail(q);
}
float deNormal(vec3 pos) {
  vec3 mins = vec3(uFp[0], uFp[1], uFp[2]), maxs = vec3(uFp[4], uFp[5], uFp[6]); float sphFold = uFp[3];
  vec4 q = vec4(pos, 1.0);
  for (int i = 0; i < NORMAL_ITERATIONS; i++) KLEIN_FOLD(q)
  return kleinTail(q);
}
float deOrbit(vec3 pos, out float trap, out int trapIter) {
  vec3 mins = vec3(uFp[0], uFp[1], uFp[2]), maxs = vec3(uFp[4], uFp[5], uFp[6]); float sphFold = uFp[3];
  vec4 q = vec4(pos, 1.0);
  trap = 1e20; trapIter = 0;
  for (int i = 0; i < ITERATIONS; i++) {
    KLEIN_FOLD(q)
    float r2 = dot(q.xyz, q.xyz);
    if (i < TRAP_ITERATIONS && r2 < trap) { trap = r2; trapIter = i; }
  }
  return kleinTail(q);
}
'''
FORMULAS = {'kleinian': dict(glsl=KLEINIAN, params=8, omega=1.2, hit=1.0, start=0.05, family='kleinian')}


def formula_params(ftype):
    """Names and ranges from Formulas/catalog.json (slider labels, music spans)."""
    def find(o):
        if isinstance(o, dict):
            if o.get('id') == ftype and 'params' in o:
                return o['params']
            o = list(o.values())
        if isinstance(o, list):
            for v in o:
                r = find(v)
                if r:
                    return r
        return None
    try:
        found = find(json.load(open(os.path.join(HERE, '..', 'Threshold', 'Formulas', 'catalog.json'))))
    except OSError:
        found = None
    return [p for p in (found or []) if not p.get('isBool')]


def music_mappings(st, ftype, all_ops, params, ignored):
    """Resolve the scene's music mappings the way MusicReactiveEngine does."""
    audio = st.get('audioReactive') or {}
    out = []
    for m in audio.get('musicReactiveMappings') or []:
        if not m.get('isEnabled', True):
            continue
        t, target = m['target'], None
        if t.startswith('formulaParam'):
            slot = int(t[len('formulaParam'):])
            if slot < len(params):
                d = params[slot]
                target = dict(kind='fp', index=d['index'], span=d['max'] - d['min'])
        elif t == 'safetyBubbleRadius':
            target = dict(kind='bubble', span=2.0, lo=0.5, hi=2.5)
        elif t == 'gradientOffset':
            target = dict(kind='grad', span=1.0)
        elif t.startswith('spaceWarp'):
            slot = int(t[len('spaceWarp'):])
            if (0 <= slot < len(all_ops) and warp_is_enabled(all_ops[slot])
                    and all_ops[slot]['type'] == 11 and m.get('spaceWarpField') == 'axisZ'):
                target = dict(kind='cox', slot=slot, span=2 * math.pi, lo=-math.pi, hi=math.pi)
        if m.get('source') not in ('composite', 'bass', 'mid', 'treble', 'beat', 'overall'):
            target = None
        if target is None:
            ignored.append('music mapping %s (%s)' % (t, m.get('spaceWarpField', m.get('source'))))
            continue
        clamp = lambda x, lo, hi: min(max(x, lo), hi)
        amount = clamp(m['amount'], -3, 3)
        lfo = m.get('lfo') or {}
        out.append(dict(target=target, source=m['source'], curve=m.get('responseCurve', 'sinusoidal'),
                        absAmount=abs(amount), sign=1 if amount >= 0 else -1,
                        inputScale=clamp(m.get('inputScale', 1), 0, 3), inputOffset=clamp(m.get('inputOffset', 0), -1, 1),
                        smoothing=max(0.02, clamp(m.get('smoothingWindow', 0), 0, 2)),
                        combo=clamp(m.get('hybridCombo', 0.35), 0, 1),
                        lfo=dict(enabled=bool(lfo.get('enabled')), frequency=lfo.get('frequency', 0.1),
                                 amplitude=lfo.get('amplitude', 0.2), shape=lfo.get('shape', 'sine'))))
    return dict(amount=audio.get('fractalAudioAmount', 1) if audio.get('fractalAudioReactiveEnabled', True) else 0,
                beatPunch=audio.get('fractalBeatPunch', 0.3), damping=clamp_f(audio.get('fractalAudioDamping', 0)),
                sensitivity=[audio.get('bassSensitivity', 1), audio.get('midSensitivity', 1),
                             audio.get('trebleSensitivity', 1), audio.get('beatSensitivity', 1)],
                mappings=out)


def clamp_f(x):
    return min(max(float(x), 0.0), 10.0)


def prepare(scene, music_scale=0.4, spin=0.0):
    """Check the scene against what is ported and work out everything the
    shader and page need, independent of the shading language."""
    st = scene.get('sceneState')
    if not st:
        sys.exit('Scene has no sceneState block (pre-schema-4 file); open and re-save it in Threshold first.')
    g, col, light, disp = st['geometry'], st['color'], st['lighting'], st['display']
    qual, bub, space = st['quality'], st['safetyBubble'], st.get('space', {})
    missing, ignored = [], []

    ftype = g['fractalType']
    if ftype not in FORMULAS:
        missing.append('formula "%s"%s' % (ftype, ' (embedded Metal source needs an MSL to GLSL translation)' if ftype == 'custom' else ''))
    all_ops = space.get('warpStack', [])
    ops = [(i, o) for i, o in enumerate(all_ops) if warp_is_enabled(o)]
    ops = [(i, o) for i, o in ops if warp_is_active(o)]
    for _, o in ops:
        if o['type'] not in WARPS:
            missing.append('transform %d (%s)' % (o['type'], WARP_NAMES.get(o['type'], '?')))
        if o.get('groupID'):
            missing.append('repeat groups')
    surf = disp.get('surfaceEffect') or {}
    if (surf.get('effect') or {}).get('id') != 'threshold.surface.simple':
        missing.append('standard lighting (ShadeSurface: spot + sun, shadows, AO, specular, cel bands)'
                       if not surf.get('effect') else 'custom surface effect "%s"' % surf['effect'].get('name'))
    grad = col['gradientState']['gradient']
    if grad['mappingMode'] not in (0, 1, 5):
        missing.append('gradient mapping mode %d' % grad['mappingMode'])
    if col['gradientState'].get('gradientPreset') in ('neonCyber', 'neonMatrix') or col.get('colorScheme', '').startswith('neon'):
        missing.append('neon colour scheme')
    conv = light.get('convolutionEffect') or {}
    conv_on = conv.get('enabled') and conv.get('strength', 0) > 0.001
    if conv_on and (conv.get('kernelSize', 3) > 5 or conv.get('combine', 'sum') != 'sum' or conv.get('symmetric') or conv.get('normalizeWeights')):
        missing.append('convolution beyond a plain 5x5 sum')
    for key, label in (('hueRotationEffect', 'hue rotation'), ('pulseEffect', 'pulse'), ('edgeDetectionEffect', 'edge outline'),
                       ('gradientCycleEffect', 'gradient cycle'), ('linearRailEffect', 'linear rail'),
                       ('juliaDriftEffect', 'julia drift'), ('beatFlashEffect', 'beat flash')):
        if (light.get(key) or {}).get('enabled'):
            missing.append(label)
    if (light.get('polarRotationEffect') or {}).get('direction', 'off') != 'off':
        missing.append('polar rotation')
    if g.get('scenePrimitives'):
        missing.append('scene primitives')
    if qual.get('boundingShapeEnabled'):
        missing.append('bounding shape')
    if disp.get('sphereProjectionEnabled'):
        missing.append('sphere projection')
    if disp.get('sphericalInversionMode', 'off') != 'off':
        missing.append('spherical inversion view')
    if bub.get('enabled') and bub.get('shape', 0) != 0:
        missing.append('non-sphere safety bubble')
    motion = st.get('motion', {})
    zoom_slot = leading_repeat(all_ops) if motion.get('infiniteZoomEnabled') else None
    if motion.get('infiniteZoomEnabled') and zoom_slot is None:
        missing.append('infinite zoom without a leading Scale Repeat (plain detail-scale zoom)')
    if missing:
        sys.exit('Cannot export yet. Not ported:\n  - ' + '\n  - '.join(sorted(set(missing))))

    if (st.get('handAttraction') or {}).get('enabled'):
        ignored.append('hand attraction (visionOS only)')
    if disp.get('platformEnabled'):
        ignored.append('platform disc (visionOS only)')

    F = FORMULAS[ftype]
    iterations = max(int(qual['baseFractalIterations']), 2)
    normal_iters = max((iterations * 2) // 5, 3)                 # ReducedSecondaryIterations
    trap_iters = min(max(int(col['colorIterations']), 0), iterations)

    params = formula_params(ftype)
    audio = music_mappings(st, ftype, all_ops, params, ignored)
    live_cox = {m['target']['slot'] for m in audio['mappings'] if m['target']['kind'] == 'cox'}
    cox_angles = {i: all_ops[i]['axis'][2] for i in live_cox}

    stops = [(s['color'][0], s['color'][1], s['color'][2], s['position']) for s in grad['stops'][:8]]
    rgb10 = lambda c: [round(min(max(x, 0), 1) * 1023) / 1023 for x in c]
    glow, bloom, fog = light['glowEffect'], light['bloomEffect'], light['fogEffect']
    fog_i = fog['intensity'] if fog.get('enabled') else 0.0
    # Frame constants as (name, type, value); each exporter writes them in its own language.
    consts = [
        ('ITERATIONS', 'define', iterations),
        ('NORMAL_ITERATIONS', 'define', normal_iters),
        ('TRAP_ITERATIONS', 'define', trap_iters),
        ('MAX_STEPS', 'define', max(int(qual['baseMaxRaySteps']), 4)),
        ('HIT_SCALE', 'float', F['hit']),
        ('START_DIST', 'float', F['start']),
        ('SMART_CAP', 'float', 1 + (F['omega'] - 1) * 3),
        ('GLOW_INTENSITY', 'float', glow['intensity']),
        ('BUBBLE_ON', 'bool', bub.get('enabled') and bub.get('strength', 0) >= 0.001),
        ('BUBBLE_FADE', 'bool', bub.get('fadeEnabled')),
        ('BUBBLE_STRENGTH', 'float', bub.get('strength', 0)),
        ('AMBIENT', 'float', min(max((surf.get('parameterValues') or [0.16])[0], 0), 1)),
        ('USE_SCENE_COLORS', 'bool', surf.get('useSceneColors', True)),
        ('GRAD_REPEAT', 'float', grad['repeatCount']),
        ('GRAD_SMOOTH', 'float', grad['smoothing']),
        ('STOPS', 'stops', stops),
        ('FOG_INTENSITY', 'float', fog_i),
        ('FOG_COLOR', 'vec3', (fog['colorRed'], fog['colorGreen'], fog['colorBlue'])),
        ('SATURATION', 'float', col['colorSchemeSaturation']),
        ('CONTRAST', 'float', col['colorSchemeContrast']),
        ('GAMMA', 'float', col['colorSchemeGamma']),
        ('VIBRANCE', 'float', col['colorSchemeVibrance']),
        ('CURVE', 'float', col['colorSchemeCurve']),
        ('SHADOWS', 'float', col['colorSchemeShadows']),
        ('HIGHLIGHTS', 'float', col['colorSchemeHighlights']),
        ('TONEMAP', 'float', col.get('tonemapStrength', 0)),
        ('VIGNETTE', 'float', col.get('vignetteStrength', 0)),
        ('GLOW_ON', 'bool', glow.get('enabled') and glow['intensity'] > 0.001),
        ('GLOW_COLOR', 'vec3', rgb10((glow['colorRed'], glow['colorGreen'], glow['colorBlue']))),
        ('BLOOM_ON', 'bool', bloom.get('enabled') and bloom['strength'] > 0.001),
        ('BLOOM_STRENGTH', 'float', bloom['strength']),
        ('BLOOM_COLOR', 'vec3', rgb10((bloom['colorRed'], bloom['colorGreen'], bloom['colorBlue']))),
    ]

    size = conv.get('kernelSize', 3) if conv_on else 1
    weights = [float(x) for x in conv.get('kernelText', '1').replace(',', ' ').replace(';', ' ').split()] if conv_on else [1.0]
    if len(weights) != size * size:
        sys.exit('Convolution kernel text does not hold %d values.' % (size * size))

    fp = (list(g.get('formulaParamValues') or []) + [0.0] * 16)[:F['params']]
    config = dict(
        name=scene.get('name', 'Scene'),
        position=g['position'],
        rotation=[g['worldRotationX'], g['worldRotationY'], g['worldRotationZ'], g['worldRotationW']],
        scale=g.get('scale', 1), detailScale=g.get('detailScale', 1),
        formulaParams=fp, gradientOffset=grad['offset'],
        renderScale=qual.get('resolutionScale', 1),
        coneStrength=min(max(qual.get('coneMarchStrength', 0.84), 0), 2) if qual.get('coneMarchingEnabled', True) else 0,
        bubbleRadius=bub.get('radius', 2.5), bubbleFadeWidth=bub.get('fadeWidth', 0.1),
        family=F['family'], ignored=ignored, audio=audio, coxAngles=cox_angles,
        params=[dict(index=p['index'], name=p['name'], min=p['min'], max=p['max']) for p in params])
    config['musicScale'] = music_scale
    # Infinite zoom: the page advances the leading Scale Repeat's phase by
    # rate * dt / log(scale) a second (RenderSettings, INFINITE ZOOM).
    if zoom_slot is not None:
        z = all_ops[zoom_slot]
        config['zoom'] = dict(rate=max(-1.5, min(1.5, motion.get('infiniteZoomRate', 0.15))),
                              logScale=math.log(max(z['p1'], 1.1)),
                              phase=z.get('p2', 0) - math.floor(z.get('p2', 0)))
    config['spin'] = spin           # auto-rotate, radians a second (0 = off)
    return dict(formula=ftype, ops=ops, live_cox=live_cox, zoom_slot=zoom_slot, consts=consts,
                mapping_mode=grad['mappingMode'], color_mix=min(max(col['colorMix'], 0), 1),
                kernel_size=size, weights=weights, blend=conv.get('strength', 0) if conv_on else 0,
                config=config)


def glsl_consts(consts):
    B = lambda b: 'true' if b else 'false'
    out = []
    for name, kind, v in consts:
        if kind == 'define':
            out.append('#define %s %d' % (name, v))
        elif kind == 'float':
            out.append('const float %s = %s;' % (name, f(v)))
        elif kind == 'bool':
            out.append('const bool %s = %s;' % (name, B(v)))
        elif kind == 'vec3':
            out.append('const vec3 %s = %s;' % (name, v3(v)))
        elif kind == 'stops':
            out.append('const int STOP_COUNT = %d;\nconst vec4 STOPS[%d] = vec4[%d](%s);' % (
                len(v), len(v), len(v), ', '.join('vec4(%s, %s, %s, %s)' % tuple(f(x) for x in s) for s in v)))
    return '\n'.join(out)


def build(scene, music_scale=0.4, spin=0.0):
    P = prepare(scene, music_scale, spin)
    F, config = FORMULAS[P['formula']], P['config']
    helpers, calls = [], []
    for i, o in P['ops']:
        h, c = WARPS[o['type']](i, o, live=i in P['live_cox'] or i == P['zoom_slot'])
        if h:
            helpers.append(h)
        calls.append(c)
    warp = '\n'.join(helpers) + '\nvoid warp(inout vec3 p, inout float ds) {\n' + '\n'.join(calls) + '\n}\n'
    mapping = {0: 'sqrt(clamp(trap, 0.0, 1.0))',
               1: 'float(trapIter) / float(ITERATIONS)',
               5: 'mix(sqrt(clamp(trap, 0.0, 1.0)), float(trapIter) / float(ITERATIONS), %s)' % f(P['color_mix'])}[P['mapping_mode']]

    scene_fs = (open(os.path.join(HERE, 'template_scene.frag')).read()
                .replace('@@CONSTS@@', glsl_consts(P['consts'])).replace('@@FORMULA@@', F['glsl'])
                .replace('@@WARP@@', warp).replace('@@MAPPING@@', mapping))
    size = P['kernel_size']
    post_fs = (open(os.path.join(HERE, 'template_post.frag')).read()
               .replace('@@SIZE@@', str(size)).replace('@@COUNT@@', str(size * size))
               .replace('@@WEIGHTS@@', ', '.join(f(w) for w in P['weights']))
               .replace('@@BLEND@@', f(P['blend'])))
    html = (open(os.path.join(HERE, 'template_page.html')).read()
            .replace('@@TITLE@@', config['name']).replace('@@CONFIG@@', config_json(config))
            .replace('@@SCENE_FS@@', scene_fs).replace('@@POST_FS@@', post_fs))
    return html, config


if __name__ == '__main__':
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('scene')
    ap.add_argument('-o', '--out')
    ap.add_argument('--music', type=float, default=0.4,
                    help='scale on the scene\'s music amount (default 0.4; 1 = as authored, 0 = still)')
    ap.add_argument('--spin', type=float, default=0.0,
                    help='auto-rotate on load at this many radians a second (default 0 = off; the panel can still turn it on)')
    ap.add_argument('--xr', action='store_true',
                    help='write the WebXR variant (an Enter VR button; default out/xr/Scene.html)')
    a = ap.parse_args()
    scene = load_scene(a.scene)
    html, config = build(scene, a.music, a.spin)
    if a.xr:
        html = xr_variant(html)
    out = a.out or os.path.join(SITE, 'xr' if a.xr else '', config['name'].replace(' ', '_') + '.html')
    html = write_page(html, out)
    print('Wrote %s (%d bytes)' % (out, len(html)))
    for note in config['ignored']:
        print('  left out: ' + note)
