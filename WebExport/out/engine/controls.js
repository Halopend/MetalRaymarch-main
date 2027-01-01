// What a person can change, page by page, as the Mac app has it: the same tabs, names and ranges (NavigationHierarchy.swift,
// ControlSpec.swift and the ContentView tabs). A control changes the scene's own file, field by field, and the scene is read
// again from that. An effect's controls are the ones its file declares with @param; this page only decides how they look.

/// The tabs along the top, and the pages in each. Input (music and hands) is not here yet.
export const TABS = [
  { name: 'Explore', pages: [{ id: 'scenes', name: 'Scenes' }] },
  { name: 'Shape', pages: [{ id: 'formula', name: 'Formula' }] },
  { name: 'Style', pages: [{ id: 'gradients', name: 'Gradients' }, { id: 'lighting', name: 'Lighting' }, { id: 'mapping', name: 'Mapping' }, { id: 'surface', name: 'Surface Effects' }, { id: 'lights', name: 'Lights' }, { id: 'atmosphere', name: 'Atmosphere' }, { id: 'cycling', name: 'Color Cycling' }] },
  { name: 'Detail', pages: [{ id: 'tuning', name: 'Tuning' }, { id: 'metrics', name: 'Metrics' }] },
];
export const MAPPINGS = [['Orbit Trap', 'Distance to orbit trap'], ['Iterations', 'Normalized iteration count'], ['Z-Depth', 'Camera depth'], ['Angle', 'Polar trap angle'], ['Normal', 'Surface normal'], ['Blended', 'Trap + iteration mix']];

/// A field of the file by its path, `fogEffect.intensity`.
export function read(body, path, usual) { let at = body; for (const key of path.split('.')) at = at?.[key]; return at ?? usual; }
export function write(body, path, value) { const keys = path.split('.'), last = keys.pop(); let at = body; for (const key of keys) at = at[key] ??= {}; at[last] = value; }

const slider = (label, path, low, high, usual, more = {}) => ({ kind: 'slider', label, low, high, get: (b) => read(b, path, usual), set: (b, x) => write(b, path, x), ...more });
const toggle = (label, path, usual = false) => ({ kind: 'switch', label, get: (b) => !!read(b, path, usual), set: (b, x) => write(b, path, x) });
const color = (label, effect, usual) => ({ kind: 'color', label, get: (b) => ['Red', 'Green', 'Blue'].map((c, k) => read(b, `${effect}.color${c}`, usual[k])), set: (b, v) => ['Red', 'Green', 'Blue'].forEach((c, k) => write(b, `${effect}.color${c}`, v[k])) });
const card = (title, tint, controls, more = {}) => ({ title, tint, controls, ...more });

/// The controls an effect's file declares, over the 16 numbers a scene keeps for it.
function declared(file, values, store) {
  return file.controls.filter((c) => !c.isHidden && c.index < 16).map((c) => ({
    kind: c.isSwitch ? 'switch' : 'slider', label: c.name, low: c.low, high: c.high, isWhole: c.isWhole,
    get: (b) => { const x = file.values(values(b))[c.index]; return c.isSwitch ? x > 0.5 : x; }, set: (b, x) => { const all = file.values(values(b)); all[c.index] = Number(x); store(b, all); },
  }));
}

/// The cards of a page for a scene. - Parameters body: the scene's file; scene: the same, read.
export function cardsOf(page, body, scene) {
  const lights = scene.surface?.file, own = body.surfaceEffect;
  switch (page) {
    case 'formula': return [
      ...(scene.formula ? [card(scene.formula.name, 'blue', [
        // A Mandelbox's first numbers are fields of their own in the file, from before formulas had lists.
        ...declared(scene.formula, () => scene.parameters, (b, all) => { b.formulaParamValues = all; if (b.fractalType === 'mandelbox') [b.minDistance, b.foldingLimit, b.sphereRadius, b.fractalScale] = all; }),
        slider('Iterations', 'fractalIterations', 2, 24, scene.iterations, { isWhole: true }),
      ])] : [card('Primitives', 'blue', [], { note: 'This scene is made of solids. Their controls are not on this page yet.' })]),
      ...(scene.transforms.length ? [card('Transform', 'indigo', [], { note: 'The scene’s space transforms are drawn. Their controls are not on this page yet.' })] : []),
    ];
    case 'lighting': return [
      card('', 'orange', [slider('Contrast', 'colorSchemeContrast', 0.75, 1.5, 1), slider('Gamma', 'colorSchemeGamma', 0.2, 2, 1), slider('Midtone Curve', 'colorSchemeCurve', -1, 1, 0)]),
      card('', 'yellow', [slider('Saturation', 'colorSchemeSaturation', 0, 3, 1.7), slider('Vibrance', 'colorSchemeVibrance', 0, 1, 0.8), slider('Shadows', 'colorSchemeShadows', -0.05, 0.05, 0), slider('Highlights', 'colorSchemeHighlights', -0.5, 3, 0)]),
      card('', 'purple', [slider('Lighting Softness', 'lightingSoftness', 0, 1, 0.35), slider('Ambient Occlusion', 'aoStrength', 0, 1, 0), slider('Filmic Tonemap', 'tonemapStrength', 0, 1, 0), slider('Vignette', 'sceneState.color.vignetteStrength', 0, 1.5, 1)]),
    ];
    case 'mapping': return [
      card('Mapping Mode', 'blue', [{ kind: 'choice', label: 'Mapping Mode', options: MAPPINGS, get: (b) => read(b, 'gradientState.gradient.mappingMode', 5), set: (b, x) => write(b, 'gradientState.gradient.mappingMode', x) }]),
      card('', 'purple', [slider('Repeat', 'gradientState.gradient.repeatCount', 0.1, 10, 1), slider('Offset', 'gradientState.gradient.offset', 0, 1, 0), slider('Gradient Easing', 'gradientState.gradient.smoothing', 0, 1, 1)]),
      card('', 'teal', [...(scene.palette.mapping === 5 ? [slider('Trap / Iteration Mix', 'colorMix', 0, 1, 0.5)] : []), slider('Color Iterations', 'colorIterations', 1, 16, 8, { isWhole: true })]),
    ];
    case 'surface': return [
      !lights ? card('Standard', 'blue', [], { note: 'The scene is shaded by the spotlight and the sun. Their controls are on the Lights page.' })
        : own?.effect ? card(lights.name, 'blue', [...declared(lights, (b) => b.surfaceEffect.parameterValues, (b, all) => { b.surfaceEffect.parameterValues = all; }), toggle('Use Scene Colors', 'surfaceEffect.useSceneColors', true)])
          : card(lights.name, 'blue', body.cellShadingEnabled && body.lightingMode !== 'simple' ? [slider('Cell Shading', 'cellShadingLevels', 2, 8, 4)] : [slider(lights.controls[0]?.name ?? 'Ambient Fill', 'simpleAmbientFill', lights.controls[0]?.low ?? 0, lights.controls[0]?.high ?? 1, 0.16)]),
    ];
    case 'lights': return [
      card('Spotlight', 'blue', [slider('Spotlight Brightness', 'spotlightBrightness', 0, 3, 1), slider('Spotlight Warmth', 'lights.spotWarmth', -1, 1, 0), slider('Spotlight Size', 'lights.spotSize', 0, 1, 0.35)]),
      card('Sun', 'orange', [slider('Sun Direction', 'lights.sunAzimuth', -180, 180, 49.399, { pair: ['lights.sunElevation', 12.234] }), slider('Sun Height', 'lights.sunElevation', -90, 90, 12.234, { pair: ['lights.sunAzimuth', 49.399] }), slider('Sun Strength', 'lights.sunStrength', 0, 3, 1)]),
    ];
    case 'atmosphere': return [
      card('Fog', 'teal', [slider('Amount', 'fogEffect.intensity', 0, 1, 0.32), color('Color', 'fogEffect', [0.01, 0.015, 0.02])], { isOn: toggle('Fog', 'fogEffect.enabled', !!body.fogEffect) }),
      card('Glow', 'yellow', [slider('Amount', 'glowEffect.intensity', 0, 2, 0), color('Color', 'glowEffect', [0.95, 0.97, 1])], { isOn: toggle('Glow', 'glowEffect.enabled') }),
      ...[[own?.atmosphere, (b) => b.surfaceEffect.atmosphereValues, (b, all) => { b.surfaceEffect.atmosphereValues = all; }], ...(own?.moreAtmospheres ?? []).map((m, k) => [m.effect, (b) => b.surfaceEffect.moreAtmospheres[k].values, (b, all) => { b.surfaceEffect.moreAtmospheres[k].values = all; }])]
        .map(([wanted, values, store]) => { const found = wanted && scene.atmospheres.find((a) => a.file.id === wanted.id || a.file.name === wanted.name); return found && card(found.file.name, 'purple', declared(found.file, values, store)); }).filter(Boolean),
      card('Bloom', 'orange', [slider('Bloom', 'bloomEffect.strength', 0, 2, 0.2), color('Color', 'bloomEffect', [1, 0.96, 0.88])], { isOn: toggle('Bloom', 'bloomEffect.enabled') }),
    ];
    case 'cycling': return [
      card('Gradient', 'teal', [slider('Speed', 'gradientCycleEffect.speed', 0, 1, 0.1), toggle('Mirror Loop', 'gradientCycleEffect.mirrorLoop', true)], { isOn: toggle('Gradient', 'gradientCycleEffect.enabled') }),
      card('Whole-Image Hue', 'purple', [slider('Speed', 'hueRotationEffect.speed', 0, 0.5, 0.1), slider('Amount', 'hueRotationEffect.intensity', 0, 1, 0.5)], { isOn: toggle('Whole-Image Hue', 'hueRotationEffect.enabled') }),
      card('Brightness Pulse', 'orange', [slider('Speed', 'pulseEffect.speed', 0, 2, 0.5), slider('Depth', 'pulseEffect.amount', 0, 1, 0.3)], { isOn: toggle('Brightness Pulse', 'pulseEffect.enabled') }),
    ];
    case 'tuning': return [card('', 'blue', [
      slider('Hit Distance', 'sceneState.quality.hitDistance', 0.5, 5, 0.5), ...(scene.steps ? [slider('Max Ray Steps', 'maxRaySteps', 16, 200, 100, { isWhole: true })] : []),
    ])];
    default: return [];
  }
}
