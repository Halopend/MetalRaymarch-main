import Foundation

/// Per-frame audio band levels feeding the music-reactive engine.
///
/// SceneFrameEvaluator scales the shared AudioHub snapshot and combines it with
/// optional platform finger input before advancing music response curves.
struct BandLevels: Sendable {
    var bass: Float = 0
    var mid: Float = 0
    var treble: Float = 0
    var beat: Float = 0
    var overall: Float = 0
    var leftIndexPinch: Float = 0
    var leftMiddlePinch: Float = 0
    var leftRingPinch: Float = 0
    var rightIndexPinch: Float = 0
    var rightMiddlePinch: Float = 0
    var rightRingPinch: Float = 0
}

/// Shared, platform-neutral engine that turns aggregated audio band levels into
/// additive `ParameterOperation`s for the layer stack.
///
/// Owned by the session's SceneFrameEvaluator. Render backends consume its
/// completed output rather than advancing independent oscillators/envelopes.
final class MusicReactiveEngine {

    /// Per-mapping data that is expensive or redundant to resolve every frame.
    ///
    /// This is rebuilt only when the active fractal type or the user-facing
    /// mapping array changes, leaving the hot path to do only frame-dependent
    /// math (source sampling, curve integration, LFO, and dispatch).
    private struct ResolvedMapping {
        let identityKey: MusicReactiveMappingKey
        let source: MusicReactiveSource
        let responseCurve: ResponseCurve
        let targetID: String
        let allowedSpan: Float
        let absAmount: Float
        let sign: Float
        let inputScale: Float
        let inputOffset: Float
        let formulaParamSlot: Int?
        let spaceWarpSlot: Int?
        let spaceWarpField: SpaceWarpField
        let smoothingTime: Float
        let hybridCombo: Float
        let lfo: LFOSettings
    }

    // MARK: - Per-mapping oscillator / envelope state

    private var phaseByMapping: [MusicReactiveMappingKey: Float] = [:]
    private var decayByMapping: [MusicReactiveMappingKey: Float] = [:]
    private var driftByMapping: [MusicReactiveMappingKey: Float] = [:]
    private var lfoPhaseByMapping: [MusicReactiveMappingKey: Float] = [:]

    // MARK: - Damped source levels (exponential follower per band)

    private var dampedBass: Float = 0
    private var dampedMid: Float = 0
    private var dampedTreble: Float = 0
    private var dampedOverall: Float = 0
    private var dampedComposite: Float = 0

    // MARK: - Cached slot-gain lookup for music-reactive triplet gains

    /// Rebuilt only when the active fractal type or triplet-gain dictionary
    /// changes — the per-frame hot path must not recompute this from scratch.
    private var cachedFractalType: FractalModelType?
    private var cachedTripletGains: [String: Float] = [:]
    private var cachedSlotGainLookup: [Int: Float] = [:]

    // MARK: - Reusable per-frame buffers

    /// Rebuilt per-frame via `removeAll(keepingCapacity: true)` so the backing
    /// storage survives and we avoid reallocating every frame while active.
    private var operationsBuffer: [ParameterOperation] = []
    private var frameIndex: UInt64 = 0

    // MARK: - Resolved mapping cache

    /// Snapshot of the last user-facing mapping set used to resolve the hot-path
    /// mapping metadata below.
    private var cachedResolvedFractalType: FractalModelType?
    /// Transform kind/order determines the descriptor-derived range of each
    /// transform field. Slider values are deliberately omitted so ordinary
    /// transform edits do not rebuild the resolved-mapping cache every frame.
    private var cachedResolvedSpaceWarpKinds: [Int32] = []
    private var cachedResolvedMappingsSnapshot: [MusicReactiveMapping] = []
    private var activeResolvedMappings: [ResolvedMapping] = []

    /// Tracks whether the music layer has been activated so it can be cleared
    /// when music reactivity is turned off.
    private(set) var layerActive: Bool = false

    /// Last observed scene-load generation. Drift/decay/phase state accumulated
    /// against the previous preset must not carry into a freshly loaded one —
    /// stale drift offsets immediately shove the new preset off its values.
    private var lastSceneLoadGeneration: UInt64?

    // MARK: - Public API

    /// Compute additive music-reactive parameter offsets from the given band
    /// levels and dispatch them through the parameter pipeline.
    ///
    /// - Parameters:
    ///   - bandLevels: Aggregated per-band audio levels (already sensitivity-scaled
    ///     and clamped to 0...1 by the caller).
    ///   - settings: Live render settings (mappings, amounts, damping, fractal type).
    ///   - deltaTime: Frame delta in seconds.
    ///   - pipeline: Shared parameter pipeline used to dispatch the audio layer.
    func process(bandLevels: BandLevels,
                 settings: RenderSettings,
                 deltaTime dt: Float,
                 pipeline: ParameterPipeline,
                 timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        layerActive = true
        isIdle = false

        let sceneGeneration = settings.sceneLoadGeneration
        if let last = lastSceneLoadGeneration, last != sceneGeneration {
            clearCurveState()
        }
        lastSceneLoadGeneration = sceneGeneration

        let damping = settings.fractalAudioDamping.clamped(to: AudioReactiveConfig.dampingRange)

        // Global damping has two effects, so the slider feels like a single
        // "calm the response" control instead of only softening the envelope:
        //   1. It smooths the incoming band levels (amplitude envelope) below.
        //   2. `motionScale` slows the response-curve dynamics (oscillation /
        //      decay / drift rates). Without this, oscillating curves keep
        //      wobbling at full speed and damping appears to "do nothing".
        // At damping 0 → full speed (1.0); damping 1 → ~15% speed (very calm).
        // Beyond 1 the motion scale keeps easing down (continuous from 0.15)
        // to 0.05 at 3, then falls off as 1/damping to 0.015 at the maximum of
        // 10. It stays positive, so the oscillation direction never inverts.
        let motionScale = Self.motionScale(forDamping: damping)

        let bass = applyDamping(current: dampedBass, target: bandLevels.bass, damping: damping, deltaTime: dt)
        dampedBass = bass
        let mid = applyDamping(current: dampedMid, target: bandLevels.mid, damping: damping, deltaTime: dt)
        dampedMid = mid
        let treble = applyDamping(current: dampedTreble, target: bandLevels.treble, damping: damping, deltaTime: dt)
        dampedTreble = treble
        let overall = applyDamping(current: dampedOverall, target: bandLevels.overall, damping: damping, deltaTime: dt)
        dampedOverall = overall

        let globalAmount = settings.fractalAudioAmount * settings.animationActivityFactor
        let beatPunch = settings.fractalBeatPunch

        // Drop (the punctuation source) is a TRANSIENT: bypass the amplitude
        // follower so global damping can't smear the snap. The "Drop" slider
        // (beatPunch) scales its intensity; default 0.3 ≈ unity gain.
        let beat = min(1.0, bandLevels.beat * (0.5 + 1.5 * beatPunch))

        // Energy = smooth band-weighted intensity. Deliberately does NOT mix in
        // the transient Drop, so Energy-driven Wave/Follow targets stay smooth.
        let bandDrive = bass * 0.55 + mid * 0.30 + treble * 0.15
        let driveTarget = min(1.0, bandDrive * 0.9)
        let drive = applyDamping(current: dampedComposite, target: driveTarget, damping: damping, deltaTime: dt)
        dampedComposite = drive

        // Reuse the buffer's backing storage across frames.
        operationsBuffer.removeAll(keepingCapacity: true)

        let activeFractalType = settings.fractalType
        let mappings = settings.effectiveMusicReactiveMappings
        let mappingSetChanged = refreshResolvedMappingsIfNeeded(
            for: activeFractalType,
            spaceWarpStack: settings.spaceWarpStack,
            mappings: mappings
        )
        if mappingSetChanged {
            // Disabled targets otherwise retain their last music layer until
            // another operation addresses them. Clear first, then publish the
            // newly isolated mapping below in this same audio frame.
            pipeline.clearMusicLayers(settings: settings)
        }

        // Drain manual re-center requests AFTER the mapping refresh (so the
        // targetID→target map is current) and BEFORE the offset loop (so this
        // frame already reflects the reset). Re-zeros drift/decay/phase for any
        // target the user just moved manually, so variation restarts from zero
        // around the fresh value instead of carrying a stale offset.
        let recenterRequests = settings.drainMusicRecenterRequests()
        if !recenterRequests.isEmpty {
            for mapping in activeResolvedMappings where recenterRequests.contains(mapping.targetID) {
                resetState(for: mapping.identityKey)
            }
        }

        let slotGainLookup = slotGainLookup(for: activeFractalType,
                                            tripletGains: settings.tripletMusicGains)

        // Transform-stack targets bypass the dispatcher: their smoothed offset is
        // folded straight into the selected spaceWarpStack[slot] field at snapshot
        // time. Collected here and written atomically below (empty write clears
        // removed/stale fields).
        var spaceWarpOffsets: [SpaceWarpFieldKey: Float] = [:]
        for mapping in activeResolvedMappings {
            // ── 1. Select audio source level (0-1) ──
            let rawSourceValue: Float
            switch mapping.source {
            case .composite: rawSourceValue = drive
            case .bass: rawSourceValue = bass
            case .mid: rawSourceValue = mid
            case .treble: rawSourceValue = treble
            case .beat: rawSourceValue = beat
            case .overall: rawSourceValue = overall
            case .leftIndexPinch: rawSourceValue = bandLevels.leftIndexPinch
            case .leftMiddlePinch: rawSourceValue = bandLevels.leftMiddlePinch
            case .leftRingPinch: rawSourceValue = bandLevels.leftRingPinch
            case .rightIndexPinch: rawSourceValue = bandLevels.rightIndexPinch
            case .rightMiddlePinch: rawSourceValue = bandLevels.rightMiddlePinch
            case .rightRingPinch: rawSourceValue = bandLevels.rightRingPinch
            }

            // ── 2. Scale audio intensity ──
            let sourceValue = min(1.0, max(0.0, rawSourceValue * mapping.inputScale + mapping.inputOffset))

            // ── 3. Compute max deviation (fraction of allowed range) ──
            let maxDeviation = mapping.allowedSpan * 0.15 * mapping.absAmount * globalAmount

            // ── 4. Apply response curve to produce a bipolar offset ──
            // Audio energy modulates the AMPLITUDE of an oscillation centered at zero,
            // so the parameter oscillates around the user's manual/animation base value.
            let delta: Float
            switch mapping.responseCurve {
            case .sinusoidal:
                // Continuous phase-locked oscillation; audio modulates amplitude.
                // When audio is silent → offset = 0 (no drift from base).
                // When audio is loud  → offset oscillates ±maxDeviation.
                // `motionScale` lets global damping slow the oscillation rate.
                let phaseSpeed: Float = (2.0 + sourceValue * 4.0) * motionScale  // faster when louder
                var phase = phaseByMapping[mapping.identityKey] ?? 0
                phase += phaseSpeed * dt
                phase = phase - floor(phase)
                phaseByMapping[mapping.identityKey] = phase
                delta = sin(phase * 2.0 * .pi) * sourceValue * maxDeviation * mapping.sign

            case .pulse:
                // Fast attack on beat onset, exponential decay.
                // Produces a sharp spike that fades, ideal for bloom/glow.
                // `motionScale` slows the decay under damping so pulses hold
                // longer and the overall response feels calmer/smoother.
                let attack = sourceValue * sourceValue  // quadratic for sharper onset
                var decay = decayByMapping[mapping.identityKey] ?? 0
                decay = max(attack, decay * exp(-6.0 * motionScale * dt))  // ~170ms decay at damping 0
                decayByMapping[mapping.identityKey] = decay
                delta = decay * maxDeviation * mapping.sign

            case .drift:
                // Heavily smoothed, slow-moving offset.
                // Audio energy gently pushes the parameter; the large smoothing
                // window makes it lag behind the beat for a "color drift" feel.
                // Higher damping lengthens the convergence time (calmer drift).
                let target = sourceValue * maxDeviation * mapping.sign
                var drifted = driftByMapping[mapping.identityKey] ?? 0
                let driftRate: Float = 2.0 / max(0.15, motionScale)  // seconds to converge
                drifted += (target - drifted) * min(1.0, dt / driftRate)
                driftByMapping[mapping.identityKey] = drifted
                delta = drifted

            case .hybrid:
                // True hybrid: large slow drift + smaller fast vibration.
                // hybridCombo controls how pronounced/energetic the fast vibration is.
                let combo = mapping.hybridCombo

                // Slow large-scale movement (drift backbone).
                // Higher damping lengthens convergence and slows the vibration.
                let target = sourceValue * maxDeviation * mapping.sign
                var drifted = driftByMapping[mapping.identityKey] ?? 0
                let driftRate: Float = 2.4 / max(0.15, motionScale)
                drifted += (target - drifted) * min(1.0, dt / driftRate)
                driftByMapping[mapping.identityKey] = drifted

                // Fast micro-vibration (wave overlay), still music-driven.
                let vibrationSpeed: Float = (6.0 + sourceValue * 8.0 + combo * 4.0) * motionScale
                var phase = phaseByMapping[mapping.identityKey] ?? 0
                phase += vibrationSpeed * dt
                phase = phase - floor(phase)
                phaseByMapping[mapping.identityKey] = phase

                let vibrationAmplitude = maxDeviation * sourceValue * (0.08 + 0.35 * combo)
                let vibration = sin(phase * 2.0 * .pi) * vibrationAmplitude * mapping.sign

                let combined = drifted + vibration
                let limit = maxDeviation * 1.2
                delta = max(-limit, min(limit, combined))
            }

            // ── 5. Optional LFO overlay ──
            var lfoOffset: Float = 0
            if mapping.lfo.enabled {
                var phase = lfoPhaseByMapping[mapping.identityKey] ?? 0
                phase += mapping.lfo.frequency * dt
                phase = phase - floor(phase)
                lfoPhaseByMapping[mapping.identityKey] = phase
                lfoOffset = mapping.lfo.shape.evaluate(phase: phase) * mapping.lfo.amplitude * maxDeviation
            }

            let rawTargetValue = delta + lfoOffset

            // ── 6. Dispatch to parameter system (LayerStack handles smoothing) ──
            // Apply triplet gain for formula param targets
            let finalOffset: Float
            if let slot = mapping.formulaParamSlot, let gain = slotGainLookup[slot] {
                finalOffset = rawTargetValue * gain
            } else {
                finalOffset = rawTargetValue
            }

            if let warpSlot = mapping.spaceWarpSlot {
                // Additive delta for the chosen field, folded into the live op at
                // snapshot time (strength by default; also param1/2 or an axis component).
                spaceWarpOffsets[SpaceWarpFieldKey(slot: warpSlot, field: mapping.spaceWarpField)] = finalOffset
            } else {
                operationsBuffer.append(
                    ParameterOperation(
                        targetID: mapping.targetID,
                        source: .audio,
                        // The music layer is itself additive, so it must receive the
                        // raw offset to apply on top of the current base value.
                        value: finalOffset,
                        timestamp: timestamp,
                        frameIndex: frameIndex,
                        smoothing: ParameterOperationSmoothing(
                            smoothingTime: mapping.smoothingTime
                        )
                    )
                )
            }
        }

        // Always publish (an empty set clears slots whose mapping was removed).
        settings.setSpaceWarpAudioOffsets(spaceWarpOffsets)

        if !operationsBuffer.isEmpty {
            pipeline.dispatchAudio(operationsBuffer, settings: settings)
            frameIndex &+= 1
        }
    }

    /// Forget the outgoing scene without restoring any of its parameter values.
    private var isIdle = false

    func discardState() {
        layerActive = false
        isIdle = false
        lastSceneLoadGeneration = nil
        clearCurveState()
        resetDamping()
    }

    /// Clears the active music layer (if any) and resets all per-target and
    /// damping state. Call when music reactivity is disabled or sources go away.
    func reset(settings: RenderSettings, pipeline: ParameterPipeline) {
        // Called every frame while music modulation is off; only the first call
        // after activity (or a scene change) has anything to clear.
        guard !isIdle else { return }
        isIdle = true
        if layerActive {
            pipeline.clearMusicLayers(settings: settings)
        }
        // Drop any music offsets the playback composer is still layering on the animation
        // (with the engine off, nothing refreshes them back toward zero each frame).
        settings.clearAudioPlaybackOffsets()
        // Same for the transform-stack offsets — nothing re-publishes them while off.
        settings.setSpaceWarpAudioOffsets([:])
        layerActive = false
        clearCurveState()
        resetDamping()
        // Discard any pending re-center requests so they don't linger across an
        // audio-off/on cycle (the curve state was just cleared anyway).
        _ = settings.drainMusicRecenterRequests()
    }

    // MARK: - Internals

    @inline(__always)
    /// Response-curve speed multiplier for a damping value. Continuous and
    /// strictly decreasing across the whole damping range.
    static func motionScale(forDamping damping: Float) -> Float {
        if damping <= 1.0 { return 1.0 - 0.85 * damping }
        if damping <= 3.0 { return 0.15 - 0.05 * (damping - 1.0) }
        return 0.15 / damping
    }

    private func applyDamping(current: Float, target: Float, damping: Float, deltaTime: Float) -> Float {
        let clampedDamping = damping.clamped(to: AudioReactiveConfig.dampingRange)
        guard clampedDamping > 0.001 else { return target }
        let responseTime = 0.02 + clampedDamping * 0.5
        let blend = 1.0 - exp(-deltaTime / responseTime)
        return current + (target - current) * blend
    }

    private func resetDamping() {
        dampedBass = 0
        dampedMid = 0
        dampedTreble = 0
        dampedOverall = 0
        dampedComposite = 0
    }

    /// Rebuild the per-mapping hot-path metadata only when the fractal type,
    /// transform kinds/order, or user-facing mapping array changes.
    @discardableResult
    private func refreshResolvedMappingsIfNeeded(for activeFractalType: FractalModelType,
                                                 spaceWarpStack: [SpaceWarpOpValue],
                                                 mappings: [MusicReactiveMapping]) -> Bool {
        // Compared in place: this runs every frame and the kinds rarely change.
        let kindsChanged = !cachedResolvedSpaceWarpKinds.elementsEqual(spaceWarpStack.lazy.map(\.type))
        guard cachedResolvedFractalType != activeFractalType ||
                kindsChanged ||
                cachedResolvedMappingsSnapshot != mappings else {
            return false
        }
        let spaceWarpKinds = spaceWarpStack.map(\.type)

        if cachedResolvedFractalType != activeFractalType ||
            cachedResolvedSpaceWarpKinds != spaceWarpKinds {
            clearCurveState()
        } else {
            resetStateForChangedMappings(previous: cachedResolvedMappingsSnapshot,
                                         next: mappings)
        }

        cachedResolvedFractalType = activeFractalType
        cachedResolvedSpaceWarpKinds = spaceWarpKinds
        cachedResolvedMappingsSnapshot = mappings
        activeResolvedMappings.removeAll(keepingCapacity: true)
        activeResolvedMappings.reserveCapacity(mappings.count)

        for mapping in mappings where mapping.isEnabled {
            guard let targetID = mapping.target.parameterTargetID(for: activeFractalType) else { continue }

            let allowed: ClosedRange<Float>
            if let slot = mapping.target.spaceWarpSlot {
                // Transform-field availability, label, and range are authored by
                // the WarpDescriptor. A stale mapping for a removed or changed
                // transform is ignored until its field is available again.
                guard spaceWarpStack.indices.contains(slot),
                      let field = spaceWarpStack[slot].kind.musicFieldDescriptor(mapping.spaceWarpField) else {
                    continue
                }
                allowed = field.range
            } else {
                allowed = mapping.target.allowedRange(for: activeFractalType)
            }

            activeResolvedMappings.append(
                ResolvedMapping(
                    identityKey: mapping.identityKey,
                    source: mapping.source,
                    responseCurve: mapping.responseCurve,
                    targetID: targetID,
                    allowedSpan: allowed.upperBound - allowed.lowerBound,
                    absAmount: abs(mapping.amount),
                    sign: mapping.amount >= 0 ? 1.0 : -1.0,
                    inputScale: mapping.inputScale,
                    inputOffset: mapping.inputOffset,
                    formulaParamSlot: mapping.target.formulaParamSlot,
                    spaceWarpSlot: mapping.target.spaceWarpSlot,
                    spaceWarpField: mapping.spaceWarpField,
                    smoothingTime: max(0.02, mapping.smoothingWindow),
                    hybridCombo: mapping.hybridCombo.clamped(to: 0.0...1.0),
                    lfo: mapping.lfo
                )
            )
        }
        return true
    }

    /// Reset curve state for mappings that were removed, newly added, or had
    /// their definition changed. This preserves continuity for other fields of
    /// the same transform when one field is adjusted independently.
    private func resetStateForChangedMappings(previous: [MusicReactiveMapping],
                                             next: [MusicReactiveMapping]) {
        let previousByKey = Dictionary(uniqueKeysWithValues: previous.filter(\.isEnabled).map { ($0.identityKey, $0) })
        let nextByKey = Dictionary(uniqueKeysWithValues: next.filter(\.isEnabled).map { ($0.identityKey, $0) })
        let activeKeys = Set(nextByKey.keys)

        for (key, previousMapping) in previousByKey {
            guard let nextMapping = nextByKey[key] else {
                resetState(for: key)
                continue
            }
            if previousMapping != nextMapping {
                resetState(for: key)
            }
        }

        for key in activeKeys where previousByKey[key] == nil {
            resetState(for: key)
        }

        pruneState(keeping: activeKeys)
    }

    private func resetState(for key: MusicReactiveMappingKey) {
        phaseByMapping.removeValue(forKey: key)
        decayByMapping.removeValue(forKey: key)
        driftByMapping.removeValue(forKey: key)
        lfoPhaseByMapping.removeValue(forKey: key)
    }

    private func clearCurveState() {
        phaseByMapping.removeAll()
        decayByMapping.removeAll()
        driftByMapping.removeAll()
        lfoPhaseByMapping.removeAll()
    }

    private func pruneState(keeping activeKeys: Set<MusicReactiveMappingKey>) {
        phaseByMapping = phaseByMapping.filter { activeKeys.contains($0.key) }
        decayByMapping = decayByMapping.filter { activeKeys.contains($0.key) }
        driftByMapping = driftByMapping.filter { activeKeys.contains($0.key) }
        lfoPhaseByMapping = lfoPhaseByMapping.filter { activeKeys.contains($0.key) }
    }

    /// Returns the cached `formulaParamSlot → gain` lookup, rebuilding it only
    /// when the active fractal type or triplet-gain dictionary actually changes.
    private func slotGainLookup(for activeFractalType: FractalModelType,
                                tripletGains: [String: Float]) -> [Int: Float] {
        if cachedFractalType != activeFractalType || cachedTripletGains != tripletGains {
            cachedFractalType = activeFractalType
            cachedTripletGains = tripletGains
            cachedSlotGainLookup.removeAll(keepingCapacity: true)

            // The Kleinian family bypasses the rest of the engine and hides its
            // Gain slider, so a saved triplet gain must not scale it unseen.
            let ignoresTripletGains = activeFractalType == .kleinian
                || activeFractalType == .theliPseudoKleinian
            if !tripletGains.isEmpty && !ignoresTripletGains {
                let triplets = ParameterNodeRegistry.shared.gestureBindableTriplets(for: activeFractalType)
                let floatParams = MusicReactiveTarget.floatFormulaParams(for: activeFractalType)
                for triplet in triplets {
                    guard let gain = tripletGains[triplet.groupName], gain != 1.0 else { continue }
                    for formulaIndex in [triplet.xFormulaIndex, triplet.yFormulaIndex, triplet.zFormulaIndex] {
                        if let slot = floatParams.firstIndex(where: { $0.index == formulaIndex }) {
                            cachedSlotGainLookup[slot] = gain
                        }
                    }
                }
            }
        }
        return cachedSlotGainLookup
    }
}
