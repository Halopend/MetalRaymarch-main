// A stand-in for music. In the app a scene can let music move its formula's numbers; a page has no music, so where a page asks for movement
// the same numbers sway as the app would move them to a steady, gently changing song (MusicReactiveEngine.swift, the "sinusoidal" response).

/// The formula numbers a scene lets music move: [{ index, base, reach, source, scale, offset }], and how much the scene damps them.
/// - Parameter body: the scene file. `formula`: its formula, as EffectFile.
export function swayOf(body, formula, values) {
  const music = body.audioReactiveConfig ?? body.sceneState?.audioReactive, mappings = music?.musicReactiveMappings ?? body.musicReactiveMappings ?? [];
  if (!formula || !music?.fractalAudioReactiveEnabled) return null;
  const numbers = formula.controls.filter((c) => !c.isSwitch), amount = Math.min(Math.max(music.fractalAudioAmount ?? 0.25, 0), 1), moved = [];
  for (const m of mappings) {
    const slot = /^formulaParam(\d+)$/.exec(m.target ?? ''), control = slot && numbers[Number(slot[1])];
    if (!control || m.isEnabled === false || (m.responseCurve ?? 'sinusoidal') !== 'sinusoidal' || !(control.high > control.low) || !(control.index < 16)) continue;
    const reach = (control.high - control.low) * 0.15 * (m.amount ?? 1) * amount; if (reach) moved.push({ index: control.index, base: values[control.index], reach, source: m.source ?? 'mid', scale: m.inputScale ?? 1, offset: m.inputOffset ?? 0, phase: 0 });
  }
  const damping = Math.min(Math.max(music.fractalAudioDamping ?? 0, 0), 10);
  return moved.length ? { moved, pace: damping <= 1 ? 1 - 0.85 * damping : damping <= 3 ? 0.15 - 0.05 * (damping - 1) : 0.15 / damping } : null;
}

/// Makes a scene's swaying numbers ones its shader reads while drawing. They join the groups a headset's fingers move (scene.held), which hold
/// three numbers each and of which a shader reads two. Call before the scene's shader is made. A number with no room left stays still.
export function take(scene) {
  const sway = scene.sway; if (!sway || sway.isTaken) return; sway.isTaken = true;
  for (const m of sway.moved) {
    let group = scene.held.find((h) => h.indices.includes(m.index)) ?? scene.held.slice(0, 2).find((h) => h.isSwayed && h.indices.length < 3);
    if (!group && scene.held.length < 2) { group = { isSwayed: true, indices: [], values: [0, 0, 0] }; group.aim = group.initial = group.values; scene.held.push(group); }
    if (!group || scene.held.indexOf(group) > 1) continue;
    if (!group.indices.includes(m.index)) { group.indices.push(m.index); group.values[group.indices.length - 1] = m.base; }
    m.group = group; m.place = group.indices.indexOf(m.index);
  }
}

/// How fast the numbers sway, against the app's pace to music. Behind a page's words the app's pace is restless.
const CALM = 0.55;

/// How loud each part of the pretend song is, 0 to 1, at a time in seconds.
function levels(t) {
  const wave = (period, phase) => 0.5 + 0.5 * Math.sin(2 * Math.PI * (t / period + phase));
  const bass = 0.35 + 0.45 * wave(4.3, 0), mid = 0.3 + 0.4 * wave(6.1, 0.3), treble = 0.2 + 0.4 * wave(3.4, 0.6);
  return { bass, mid, treble, overall: (bass + mid + treble) / 3, composite: Math.min(1, 0.9 * (0.55 * bass + 0.3 * mid + 0.15 * treble)), beat: 0 };
}

/// Moves a scene's swaying numbers on by a time in seconds. True if any moved.
export function move(scene, time, by) {
  const sway = scene.sway; if (!sway?.isTaken) return false; const heard = levels(time); let isMoved = false;
  for (const m of sway.moved) {
    if (!m.group) continue; const level = Math.min(Math.max((heard[m.source] ?? 0) * m.scale + m.offset, 0), 1);
    m.phase = (m.phase + (2 + 4 * level) * sway.pace * CALM * by) % 1;
    const values = [...m.group.values]; values[m.place] = m.base + Math.sin(2 * Math.PI * m.phase) * level * m.reach; m.group.values = m.group.aim = values; isMoved = true;
  }
  return isMoved;
}
