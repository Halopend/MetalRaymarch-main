import Testing
@testable import Threshold

@Suite("GPU parameter bake eligibility")
struct ShaderParameterBakeTests {
    @Test("Headset edits stay live through pauses after compilation can resume")
    func headsetInteraction() {
        var edits = RecentShaderControls()
        let control = ShaderControl.parameter(ParameterTargetID.Core.colorMix)
        edits.touch(control, at: 0)
        edits.touch(control, at: 1)
        #expect(edits.isInteracting(at: 2.9))
        #expect(!edits.isInteracting(at: 3))
        let live = edits.active(at: 20, lifetime: 20)
        #expect(live == [control])
        let expired = edits.active(at: 21, lifetime: 20)
        #expect(expired.isEmpty)
    }

    @Test("Five distinct controls stay live, with independent idle deadlines")
    func recentEdits() {
        var edits = RecentShaderControls()
        let controls = (0..<6).map { ShaderControl.parameter(String($0)) }
        for control in controls.prefix(5) { edits.touch(control, at: 0) }
        edits.touch(controls[0], at: 2)
        edits.touch(controls[5], at: 3)
        let full = edits.active(at: 4)
        #expect(full == [controls[2], controls[3], controls[4], controls[0], controls[5]])
        let remaining = edits.active(at: 5)
        #expect(remaining == [controls[0], controls[5]])
        let expired = edits.active(at: 8)
        #expect(expired.isEmpty)
    }

    @Test("A manual edit excludes even a matching cached literal until released")
    func manualEdit() throws {
        let settings = RenderSettings()
        let uniforms = Uniforms()
        let mix = try #require(MemoryLayout<Uniforms>.offset(of: \.colorMix)) / 4
        var tracker = ShaderParameterBakeTracker(rebuildInterval: 0)
        var frame = settings.snapshot()
        _ = tracker.observe(uniforms, settings: frame, at: 0)
        let full = tracker.observe(uniforms, settings: frame, at: 1)
        #expect(full?.words[mix] != nil)
        settings.recordControlEdit(.parameter(ParameterTargetID.Core.colorMix))
        frame = settings.snapshot()
        let partial = tracker.observe(uniforms, settings: frame, at: 1.01)
        #expect(partial != nil)
        #expect(partial?.words[mix] == nil)
        #expect(tracker.standIns(uniforms).allSatisfy { $0.words[mix] == nil })
        frame.shaderParameterDrivers.recentControls = []
        _ = tracker.observe(uniforms, settings: frame, at: 7)
        let restored = tracker.observe(uniforms, settings: frame, at: 8)
        #expect(restored?.words[mix] != nil)
    }

    @Test("A moving word stays live while other words bake. A baked edit falls back immediately.")
    func mixedControlsAndCooldown() throws {
        var tracker = ShaderParameterBakeTracker(settleTime: 0.5, rebuildInterval: 1)
        let unsettled = tracker.update([1, 10, nil], at: 0)
        #expect(unsettled == nil)
        let firstResult = tracker.update([1, 11, nil], at: 0.5)
        let first = try #require(firstResult)
        #expect(first.words == [1, nil, nil])
        #expect(first.matches([1, 99, 0]))
        #expect(!first.matches([nil, 11, nil]))

        let edited = tracker.update([2, 12, nil], at: 0.6)
        #expect(edited == nil)
        let stillMoving = tracker.update([3, 13, nil], at: 1.0)
        #expect(stillMoving == nil)
        let secondResult = tracker.update([3, 14, nil], at: 1.5)
        let second = try #require(secondResult)
        #expect(second.words == [3, nil, nil])
        #expect(first.cacheKey != second.cacheKey)
        #expect(!first.matches([3, 14, nil]))
    }

    @Test("Identity distinguishes equal values in different slots and signed zero")
    func exactWordIdentity() throws {
        func key(_ words: [UInt32?]) throws -> String {
            var tracker = ShaderParameterBakeTracker()
            _ = tracker.update(words, at: 1)
            let result = tracker.update(words, at: 2)
            return try #require(result).cacheKey
        }
        #expect(try key([0, nil]) != key([nil, 0]))
        #expect(try key([Float(0).bitPattern]) != key([Float(-0.0).bitPattern]))
        #expect(try key([UInt32.max, nil]) == key([UInt32.max, nil]))
    }

    @Test("Stereo disagreement and music assignment immediately invalidate matching literals")
    func driverAndStereoExclusion() throws {
        let settings = RenderSettings()
        var uniforms = Uniforms()
        uniforms.colorMix = 0.25
        uniforms.foldingLimit = 0.75
        let mix = try #require(MemoryLayout<Uniforms>.offset(of: \.colorMix)) / 4
        let fold = try #require(MemoryLayout<Uniforms>.offset(of: \.foldingLimit)) / 4
        let saturation = try #require(MemoryLayout<Uniforms>.offset(of: \.colorScheme.saturation)) / 4

        var tracker = ShaderParameterBakeTracker(settleTime: 0.25, rebuildInterval: 0.5)
        var frame = settings.snapshot()
        frame.shaderParameterDrivers = ShaderParameterDrivers()
        _ = tracker.observe(uniforms, settings: frame, at: 0)
        let initialResult = tracker.observe(uniforms, settings: frame, at: 0.25)
        let initial = try #require(initialResult)
        #expect(initial.words[mix] == uniforms.colorMix.bitPattern)
        frame.shaderParameterDrivers.mappings = [
            MusicReactiveMapping(target: .colorMix, source: .bass, amount: 1, isEnabled: true),
            MusicReactiveMapping(target: .saturation, source: .mid, amount: 1, isEnabled: true)
        ]
        let newlyMapped = tracker.observe(uniforms, settings: frame, at: 0.3)
        #expect(newlyMapped == nil)
        let mappedResult = tracker.observe(uniforms, settings: frame, at: 0.8)
        let mapped = try #require(mappedResult)
        #expect(mapped.words[mix] == nil)
        #expect(mapped.words[saturation] == nil)
        #expect(mapped.words[fold] == uniforms.foldingLimit.bitPattern)
        var second = uniforms
        second.foldingLimit = 1
        let eyeChanged = tracker.observe(uniforms, second: second, settings: frame, at: 0.9)
        #expect(eyeChanged == nil)
        let stereoResult = tracker.observe(uniforms, second: second, settings: frame, at: 1.4)
        let stereo = try #require(stereoResult)
        #expect(stereo.words[fold] == nil)
    }

    @Test("Only the optional channels actually carried by a keyframe stay live")
    func keyframeChannels() throws {
        let settings = RenderSettings()
        settings.withPersistenceSuppressed {
            settings.isAnimationPlaying = true
            settings.applyAnimationKeyframeBatch(.init(
                minDistance: 0.8, foldingLimit: 1, sphereRadius: 0.5, fractalScale: 2,
                scale: 1, position: .zero, detailScale: 1, worldRotation: .init(ix: 0, iy: 0, iz: 0, r: 1),
                baseFractalIterations: nil, baseMaxRaySteps: 64, formulaParamValues: nil,
                legacyProjectionBlend: 0.5, legacyProjectionRadius: 1))
        }
        var frame = settings.snapshot()
        frame.shaderParameterDrivers.mappings = []
        frame.shaderParameterDrivers.gestures = [:]
        var tracker = ShaderParameterBakeTracker()
        let uniforms = Uniforms()
        _ = tracker.observe(uniforms, settings: frame, at: 0)
        let settled = tracker.observe(uniforms, settings: frame, at: 1)
        let plan = try #require(settled)
        let iterations = try #require(MemoryLayout<Uniforms>.offset(of: \.fractalIterations)) / 4
        let steps = try #require(MemoryLayout<Uniforms>.offset(of: \.maxRaySteps)) / 4
        let radius = try #require(MemoryLayout<Uniforms>.offset(of: \.sphereProjectionRadius)) / 4
        #expect(plan.words[iterations] == 0)
        #expect(plan.words[steps] == nil)
        #expect(plan.words[radius] == nil)
    }

    @Test("Music follows its authored transform through simplification and leaves its neighbour baked")
    func mappedPackedTransform() throws {
        let settings = RenderSettings()
        settings.withPersistenceSuppressed {
            settings.spaceWarpStack = [warpOp(.twist, strength: 0), warpOp(.bend), warpOp(.ripple)]
            settings.musicReactiveMappings = [
                MusicReactiveMapping(target: .spaceWarp2, source: .bass, amount: 1, isEnabled: true),
                MusicReactiveMapping(target: .spaceWarp2, source: .mid, amount: 1, isEnabled: true,
                                     spaceWarpField: .param2)
            ]
            settings.fractalAudioReactiveEnabled = true
        }
        let frame = settings.snapshot()
        var uniforms = Uniforms()
        uniforms.spaceWarpStack = frame.spaceWarpStack
        let base = try #require(MemoryLayout<Uniforms>.offset(of: \.spaceWarpStack.ops)) / 4
        let strength = try #require(MemoryLayout<SpaceWarpOp>.offset(of: \.strength)) / 4
        var tracker = ShaderParameterBakeTracker()
        _ = tracker.observe(uniforms, settings: frame, at: 0)
        let planResult = tracker.observe(uniforms, settings: frame, at: 1)
        let plan = try #require(planResult)
        #expect(plan.words[base + strength] == uniforms.spaceWarpStack.ops.0.strength.bitPattern)
        let ripple = base + MemoryLayout<SpaceWarpOp>.stride / 4
        let frequency = try #require(MemoryLayout<SpaceWarpOp>.offset(of: \.p1)) / 4
        let phase = try #require(MemoryLayout<SpaceWarpOp>.offset(of: \.p2)) / 4
        #expect(plan.words[ripple + strength] == nil)
        #expect(plan.words[ripple + phase] == nil)
        #expect(plan.words[ripple + frequency] == uniforms.spaceWarpStack.ops.1.p1.bitPattern)
    }

    @Test("A word that keeps breaking its plan has to hold still for longer, and a quiet spell forgives it")
    func repeatOffenderBackoff() throws {
        var tracker = ShaderParameterBakeTracker(settleTime: 0.5, rebuildInterval: 0, calmTime: 2)
        func words(_ values: [UInt32?], at time: Double) -> [UInt32?]? {
            tracker.update(values, at: time)?.words
        }
        _ = words([1, 7], at: 0)
        let settled = words([1, 7], at: 0.5)
        #expect(settled == [1, 7])
        // First break is free: the neighbour stays baked, the word returns after one settle time.
        let firstBreak = words([2, 7], at: 1.0)
        #expect(firstBreak == [nil, 7])
        let firstReturn = words([2, 7], at: 1.5)
        #expect(firstReturn == [2, 7])
        // Second break doubles the wait.
        let secondBreak = words([3, 7], at: 2.0)
        #expect(secondBreak == [nil, 7])
        let stillWaiting = words([3, 7], at: 2.5)
        #expect(stillWaiting == [nil, 7])
        let secondReturn = words([3, 7], at: 3.0)
        #expect(secondReturn == [3, 7])
        // Quiet for longer than calmTime: the next edit counts as a first break again.
        let forgivenBreak = words([4, 7], at: 6.0)
        #expect(forgivenBreak == [nil, 7])
        let forgivenReturn = words([4, 7], at: 6.5)
        #expect(forgivenReturn == [4, 7])
    }

    @Test("Earlier plans whose literals all still hold are offered as stand-ins, most literals first")
    func standInPlans() throws {
        var frame = RenderSettings().snapshot()
        frame.shaderParameterDrivers = ShaderParameterDrivers()
        var uniforms = Uniforms()
        uniforms.colorMix = 0.25
        let mix = try #require(MemoryLayout<Uniforms>.offset(of: \.colorMix)) / 4

        var tracker = ShaderParameterBakeTracker(settleTime: 0.25, rebuildInterval: 0)
        _ = tracker.observe(uniforms, settings: frame, at: 0)
        let fullResult = tracker.observe(uniforms, settings: frame, at: 0.25)
        let full = try #require(fullResult)
        #expect(full.words[mix] == uniforms.colorMix.bitPattern)

        var edited = uniforms
        edited.colorMix = 0.5
        let partialResult = tracker.observe(edited, settings: frame, at: 0.3)
        let partial = try #require(partialResult)
        #expect(partial.words[mix] == nil)
        #expect(tracker.standIns(edited).map(\.cacheKey) == [partial.cacheKey])
        // Back at the old value before the new one settles: the full plan holds again.
        #expect(tracker.standIns(uniforms).map(\.cacheKey) == [full.cacheKey, partial.cacheKey])
        #expect(tracker.standIns(uniforms, second: edited).map(\.cacheKey) == [partial.cacheKey])
    }
}
