#!/usr/bin/env python3
"""Export a Threshold scene (.thresh) to a standalone WebGPU page (WGSL).

Prototype, sibling of thresh_to_three.py. It reuses that script's scene
analysis (prepare(): what is ported, the frame constants, the music
mappings, the page config) and writes the same shader in WGSL instead of
GLSL, drawn with plain WebGPU instead of three.js. It covers exactly what
thresh_to_three.py covers and refuses the same scenes.

Usage:  python3 thresh_to_wgsl.py SCENE.thresh [-o out/webgpu/Scene.html]
"""
import argparse, json, math, os, sys

import thresh_to_three as T
from thresh_to_three import f, coxeter_honeycomb, coxeter_mirrors

HERE = os.path.dirname(os.path.abspath(__file__))


def v3(v):
    return 'vec3f(%s, %s, %s)' % (f(v[0]), f(v[1]), f(v[2]))


def strength(op):
    return min(max(op['strength'], 0.0), 1.0)


# ── Transforms: same maths as the GLSL emitters in thresh_to_three.py.
#    Each call runs inside warp(), where `p` and `ds` are local vars. ────────
def emit_coxeter(i, op, cox_slot=None):
    t = strength(op)
    p = max(round(op['p1']), 2)
    q = max(round(op.get('p2', 0)), 2)
    axis = op['axis']
    r = max(round(axis[0]), 0)
    size = axis[1] if axis[1] > 0 else 1.0
    m = coxeter_honeycomb(p, q, r, size) or coxeter_mirrors(p, q, size)
    angle = axis[2]
    live = cox_slot is not None
    rot = live or abs(angle) > 1e-6
    if live:                                          # music drives the source angle
        c, s, ns = 'uni.cox[%d].x' % cox_slot, 'uni.cox[%d].y' % cox_slot, '(-uni.cox[%d].y)' % cox_slot
    else:
        c, s, ns = f(math.cos(angle)), f(math.sin(angle)), f(-math.sin(angle))
    L = ['// Coxeter fold [%d,%d%s], size %s (warpCoxeterFold)' % (p, q, ',%d' % r if m['p2'] < 0 else '', f(size)),
         'fn coxeter%d(p: vec3f, deScale: ptr<function, f32>) -> vec3f {' % i,
         '  *deScale = 1.0;']
    L.append('  var q = vec3f(%s * p.x - %s * p.z, p.y, %s * p.x + %s * p.z);' % (c, s, s, c) if rot else '  var q = p;')
    fold0 = 'if (q.x < 0.0) { q.x = -q.x; folded = true; }'
    fold = lambda n: 'd = dot(q, %s); if (d < 0.0) { q -= 2.0 * d * %s; folded = true; }' % (n, n)
    sphere = ('rel = q - centre; d = dot(rel, rel); if (d < R2) { let k = R2 / max(d, 1e-12); '
              'q = centre + rel * k; stretch *= k; folded = true; }')
    body, passes, stretch = [fold0, fold('n1')], 16, False
    if m['p2'] < 0:                                   # rank-4 honeycomb
        L.append('  const n1 = %s;' % v3((m['p1'], math.sqrt(max(1 - m['p1'] ** 2, 0)), 0)))
        L.append('  const n2 = %s;' % v3((0, m['p2'], math.sqrt(max(1 - m['p2'] ** 2, 0)))))
        body.append(fold('n2')); passes = 64
        if m['ay'] > 0:
            L.append('  const centre = %s; const R2: f32 = %s;' % (v3((0, 0, m['ax'])), f(m['ay'] ** 2)))
            body.append(sphere); stretch = True
        else:
            body.append('if (q.z > %s) { q.z = %s - q.z; folded = true; }' % (f(m['ax']), f(2 * m['ax'])))
    else:
        L.append('  const n1 = %s;' % v3((m['p1'], m['p2'], 0)))
        if m['ay'] > 0:                               # spherical
            L.append('  const n2 = %s;' % v3((0, m['ax'], m['ay'])))
            body.append(fold('n2')); passes = 16
        elif m['ay'] == 0:                            # Euclidean
            body.append('if (q.y > %s) { q.y = %s - q.y; folded = true; }' % (f(m['ax']), f(2 * m['ax']))); passes = 64
        else:                                         # hyperbolic
            L.append('  const centre = %s; const R2: f32 = %s;' % (v3((0, m['ax'], 0)), f(m['ay'] ** 2)))
            body.append(sphere); passes = 48; stretch = True
    L.append('  var d = 0.0; var rel = vec3f(0.0); var stretch = 1.0;')
    L.append('  for (var i = 0; i < %d; i++) {' % passes)
    L.append('    var folded = false;')
    L += ['    ' + b for b in body]
    L.append('    if (!folded) { break; }')
    L.append('  }')
    if stretch:
        L.append('  *deScale = max(mix(1.0, stretch, %s), 1e-3);' % f(t))
    if rot:
        L.append('  q = vec3f(%s * q.x + %s * q.z, q.y, %s * q.x + %s * q.z);' % (c, s, ns, c))
    L.append('  return mix(p, q, %s);' % f(t))
    L.append('}')
    call = '  { var s = 1.0; p = coxeter%d(p, &s); ds *= s; }' % i
    return '\n'.join(L), call


def emit_inversion(i, op, cox_slot=None):
    centre = op.get('controlAxis') or T.LATE_AXIS_DEFAULT[5]
    r = max(op['p1'], 0.05)
    call = ('  { // Sphere Inversion (transformRadialWarpOp, kind 5)\n'
            '    let c = %s; let rel = p - c;\n'
            '    let b = mix(1.0, clamp(%s / max(dot(rel, rel), 1e-6), 0.05, 20.0), %s);\n'
            '    p = c + rel * b; ds *= max(b, 1e-3); }') % (v3(centre), f(r * r), f(strength(op)))
    return '', call


def emit_offset_fold(i, op, cox_slot=None):
    return '', '  p = mix(p, abs(p + %s), %s);   // Offset Fold' % (v3(op['axis']), f(strength(op)))


def emit_tiling(i, op, cox_slot=None):
    size = max(op['p1'], 0.05)
    prop = op.get('controlAxis') or (1.0, 1.0, 1.0)
    edge = [0.0 if x < 0.05 else max(size * x, 0.05) for x in prop]
    L = ['  { // Tiling (warpTiling): cell edge per axis, 0 = that axis does not repeat',
         '    let s = %s; let cu = p / max(s, vec3f(1e-6));' % v3(edge),
         '    let cell = sign(cu) * floor(abs(cu) + 0.5);       // round half away from zero, as Metal does',
         '    var q = p - s * cell;']
    if op.get('control2', 0) > 0.5:
        L.append('    q = mix(q, -q, step(vec3f(0.5), abs(cell) % vec3f(2.0)) * step(vec3f(1e-9), s));   // mirror cells')
    L.append('    p = mix(p, q, %s); }' % f(strength(op)))
    return '', '\n'.join(L)


WARPS = {5: emit_inversion, 11: emit_coxeter, 14: emit_tiling, 16: emit_offset_fold}

# ── Formulas ───────────────────────────────────────────────────────────────
KLEINIAN = '''
fn fp(i: i32) -> f32 { return uni.fp[i / 4][i % 4]; }
// min(max()) rather than clamp(): scenes author Mins > Maxs on some axes.
fn kleinFold(q: vec4f, mins: vec3f, maxs: vec3f, sphFold: f32) -> vec4f {
  let p = min(max(q.xyz, mins), maxs) * 2.0 - q.xyz;
  return vec4f(p, q.w) * max(sphFold / max(dot(p, p), 1e-6), 1.0);
}
fn kleinTail(q: vec4f) -> f32 {
  let rxy2 = dot(q.xy, q.xy);
  let rxy = sqrt(rxy2);
  let invLen = inverseSqrt(max(q.z * q.z + rxy2, 1e-12));
  return 0.7 * max(rxy - fp(7), rxy * q.z * invLen) / max(q.w, 1e-6);
}
fn deFull(pos: vec3f) -> f32 {
  let mins = vec3f(fp(0), fp(1), fp(2)); let maxs = vec3f(fp(4), fp(5), fp(6)); let sphFold = fp(3);
  var q = vec4f(pos, 1.0);
  for (var i = 0; i < ITERATIONS; i++) { q = kleinFold(q, mins, maxs, sphFold); }
  return kleinTail(q);
}
fn deNormal(pos: vec3f) -> f32 {
  let mins = vec3f(fp(0), fp(1), fp(2)); let maxs = vec3f(fp(4), fp(5), fp(6)); let sphFold = fp(3);
  var q = vec4f(pos, 1.0);
  for (var i = 0; i < NORMAL_ITERATIONS; i++) { q = kleinFold(q, mins, maxs, sphFold); }
  return kleinTail(q);
}
fn deOrbit(pos: vec3f, trap: ptr<function, f32>, trapIter: ptr<function, i32>) -> f32 {
  let mins = vec3f(fp(0), fp(1), fp(2)); let maxs = vec3f(fp(4), fp(5), fp(6)); let sphFold = fp(3);
  var q = vec4f(pos, 1.0);
  *trap = 1e20; *trapIter = 0;
  for (var i = 0; i < ITERATIONS; i++) {
    q = kleinFold(q, mins, maxs, sphFold);
    let r2 = dot(q.xyz, q.xyz);
    if (i < TRAP_ITERATIONS && r2 < *trap) { *trap = r2; *trapIter = i; }
  }
  return kleinTail(q);
}
'''
FORMULAS = {'kleinian': KLEINIAN}


def wgsl_consts(consts):
    out = []
    for name, kind, v in consts:
        if kind == 'define':
            out.append('const %s: i32 = %d;' % (name, v))
        elif kind == 'float':
            out.append('const %s: f32 = %s;' % (name, f(v)))
        elif kind == 'bool':
            out.append('const %s = %s;' % (name, 'true' if v else 'false'))
        elif kind == 'vec3':
            out.append('const %s = %s;' % (name, v3(v)))
        elif kind == 'stops':
            stops = v or [(1.0, 1.0, 1.0, 0.0)]       # WGSL has no zero-length arrays
            out.append('const STOP_COUNT: i32 = %d;' % len(v))
            # var<private>, not const: the gradient search indexes it at run time.
            out.append('var<private> STOPS: array<vec4f, %d> = array<vec4f, %d>(%s);' % (
                len(stops), len(stops), ', '.join('vec4f(%s, %s, %s, %s)' % tuple(f(x) for x in s) for s in stops)))
    return '\n'.join(out)


def build(scene, music_scale=0.4, spin=0.0):
    P = T.prepare(scene, music_scale, spin)
    config = P['config']
    unported = sorted({T.WARP_NAMES.get(o['type'], str(o['type'])) for _, o in P['ops'] if o['type'] not in WARPS})
    if unported:
        sys.exit('Cannot export to WGSL yet. Not ported: ' + ', '.join(unported) + ' (the three.js exporter has them)')
    cox_slots = {i: k for k, i in enumerate(sorted(P['live_cox']))}   # transform slot -> uni.cox index
    helpers, calls = [], []
    for i, o in P['ops']:
        h, c = WARPS[o['type']](i, o, cox_slots.get(i))
        if h:
            helpers.append(h)
        calls.append(c)
    warp = ('\n'.join(helpers) + '\nfn warp(pIn: vec3f, dsOut: ptr<function, f32>) -> vec3f {\n'
            '  var p = pIn; var ds = 1.0;\n' + '\n'.join(calls) + '\n  *dsOut = ds;\n  return p;\n}\n')
    mapping = {0: 'sqrt(clamp(trap, 0.0, 1.0))',
               1: 'f32(trapIter) / f32(ITERATIONS)',
               5: 'mix(sqrt(clamp(trap, 0.0, 1.0)), f32(trapIter) / f32(ITERATIONS), %s)' % f(P['color_mix'])}[P['mapping_mode']]

    scene_wgsl = (open(os.path.join(HERE, 'template_scene.wgsl')).read()
                  .replace('@@COX_SLOTS@@', str(max(len(cox_slots), 1)))
                  .replace('@@CONSTS@@', wgsl_consts(P['consts'])).replace('@@FORMULA@@', FORMULAS[P['formula']])
                  .replace('@@WARP@@', warp).replace('@@MAPPING@@', mapping))
    size = P['kernel_size']
    post_wgsl = (open(os.path.join(HERE, 'template_post.wgsl')).read()
                 .replace('@@SIZE@@', str(size)).replace('@@COUNT@@', str(size * size))
                 .replace('@@WEIGHTS@@', ', '.join(f(w) for w in P['weights']))
                 .replace('@@BLEND@@', f(P['blend'])))
    config['coxSlots'] = {str(i): k for i, k in cox_slots.items()}
    html = (open(os.path.join(HERE, 'template_page_webgpu.html')).read()
            .replace('@@TITLE@@', config['name']).replace('@@CONFIG@@', T.config_json(config))
            .replace('@@SCENE_WGSL@@', scene_wgsl).replace('@@POST_WGSL@@', post_wgsl))
    return html, config, scene_wgsl, post_wgsl


if __name__ == '__main__':
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('scene')
    ap.add_argument('-o', '--out')
    ap.add_argument('--music', type=float, default=0.4,
                    help='scale on the scene\'s music amount (default 0.4; 1 = as authored, 0 = still)')
    ap.add_argument('--spin', type=float, default=0.0, help='auto-rotate on load, radians a second (default 0 = off)')
    ap.add_argument('--wgsl', action='store_true', help='also write the two shaders next to the page, for a validator')
    a = ap.parse_args()
    html, config, scene_wgsl, post_wgsl = build(T.load_scene(a.scene), a.music, a.spin)
    out = a.out or os.path.join(HERE, 'out', 'webgpu', config['name'].replace(' ', '_') + '.html')
    html = T.write_page(html, out)
    print('Wrote %s (%d bytes)' % (out, len(html)))
    if a.wgsl:
        stem = os.path.splitext(out)[0]
        open(stem + '.scene.wgsl', 'w').write(scene_wgsl)
        open(stem + '.post.wgsl', 'w').write(post_wgsl)
    for note in config['ignored']:
        print('  left out: ' + note)
