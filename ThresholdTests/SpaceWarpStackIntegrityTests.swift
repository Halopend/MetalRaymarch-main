//
//  SpaceWarpStackIntegrityTests.swift
//  ThresholdTests
//
//  The Transformations editor assumes one groupID names exactly ONE contiguous
//  run of the flat warp stack (StackUnit ForEach identity, group cards, and every
//  groupID-scoped mutation). In-app edits preserve that invariant, but scene and
//  preset JSON is external input — a hand-edited, merged, or foreign file can
//  repeat a groupID after an interloper op. These tests pin the decode-time heal
//  (`normalizingGroupContiguity`) and both file lanes that feed the live stack:
//  the canonical `sceneState.space.warpStack` and the legacy flat `spaceWarpOps`.
//

import Foundation
import Testing
@testable import Threshold

@Suite("Space warp stack integrity — groups and live simplification")
struct SpaceWarpStackIntegrityTests {

    @Test("Shear retains the signed slope and selected axes across scene and GPU packing")
    func shearRoundTrip() throws {
        for plane in ShearPlane.allCases {
            let op = warpOp(.shear, strength: -0.75, p1: Float(plane.rawValue), p2: 1)
            let restored = try JSONDecoder().decode(SpaceWarpOpValue.self, from: JSONEncoder().encode(op))
            #expect(restored == op)
            let packed = try #require(packedOps(cSpaceWarpStack(from: [restored])).first)
            #expect(packed.type == 28)
            #expect(packed.strength == -0.75)
            #expect(packed.p1 == Float(plane.rawValue))
            #expect(packed.p2 == 1)
        }
        #expect(SpaceWarpStackSimplifier.simplify([warpOp(.shear, strength: 0)]).isEmpty)
    }

    /// The editor's invariant: once a groupID's contiguous run ends, that id
    /// never appears again later in the stack.
    private func groupRunsAreContiguous(_ stack: [SpaceWarpOpValue]) -> Bool {
        var closed: Set<UUID> = []
        var current: UUID?
        for op in stack {
            if op.groupID != current {
                if let finished = current { closed.insert(finished) }
                current = op.groupID
                if let groupID = op.groupID, closed.contains(groupID) { return false }
            }
        }
        return true
    }

    private func groupedOp(_ kind: SpaceWarpKind, groupID: UUID,
                           iterations: Int = 4,
                           mode: SpaceWarpGroupMode = .mandelboxRecurrence) -> SpaceWarpOpValue {
        var op = SpaceWarpOpValue(kind: kind)
        op.groupID = groupID
        op.groupIterations = iterations
        op.groupMode = mode
        return op
    }

    private func packedOps(_ stack: SpaceWarpStack) -> [SpaceWarpOp] {
        withUnsafePointer(to: stack.ops) { tuple in
            tuple.withMemoryRebound(to: SpaceWarpOp.self, capacity: Int(kMaxSpaceWarpOps)) {
                Array(UnsafeBufferPointer(start: $0, count: Int(stack.count)))
            }
        }
    }

    // MARK: - Shader-preserving simplification

    @Test("Signed warps and zero-turn repeats keep their operands, grouping, and shader bits")
    func signedWarpsAndRepeats() throws {
        let steps = warpGroup([
            warpOp(.vortex, strength: -120, p1: 1.5, axis: SIMD3(0, 0, 0.25)),
            warpOp(.spiralRepeat, strength: 0, p1: 2, p2: -0.25, axis: SIMD3(0, -0.5, 0)),
            warpOp(.juliaStep, strength: 3, p1: -0.5, p2: 0.25),
            warpOp(.pinchBulge, strength: -0.8, p1: 2, axis: SIMD3(0.5, -1, 1.5)),
            warpOp(.helicalRepeat, strength: 0, p1: 1.25, p2: 0.75)
        ], iterations: 2)
        let restored = try JSONDecoder().decode([SpaceWarpOpValue].self, from: JSONEncoder().encode(steps))
        #expect(restored == steps)
        let stack = cSpaceWarpStack(from: restored)
        let ops = packedOps(stack)
        try #require(ops.map(\.type) == [22, 23, 24, 25, 26])
        #expect(ops.map(\.strength) == steps.map(\.strength))
        #expect(ops[0].groupControl == (5 | (2 << 8)))
        #expect(ops[0].axisZ == 1)
        #expect(ops[1].axisY == -1)
        #expect(abs(ops[1].p1 - logf(2)) < 1e-6 && ops[1].p2 == 0.75)
        #expect(ops[2].p1 == -0.5 && ops[2].p2 == 0.25)
        #expect(SIMD3(ops[3].axisX, ops[3].axisY, ops[3].axisZ) == steps[3].axis)
        #expect(ops[4].p1 == 1.25 && ops[4].p2 == 0.75)
        let mask: Int32 = (0b11111 << 22) | (1 << kSpaceWarpTypeMaskGroupBit)
        #expect(spaceWarpTypeMask(restored) == mask)
        #expect(spaceWarpTypeMask(packed: stack) == mask)

        let zero = steps.map { warpOp($0.kind, strength: 0) }
        #expect(SpaceWarpStackSimplifier.simplify(zero).map(\.kind) == [.spiralRepeat, .helicalRepeat])
    }

    @Test("Signed scales preserve zero and tiny factors; only one is identity")
    func signedScaleIdentityMatchesShader() {
        let strengths: [Float] = [-0.00005, 0, 0.00005, Float(1).nextDown, 1, Float(1).nextUp]
        for strength in strengths {
            var scale = SpaceWarpOpValue(kind: .scale)
            scale.strength = strength
            let packed = packedOps(cSpaceWarpStack(from: [scale]))
            if strength == 1 {
                #expect(packed.isEmpty)
            } else {
                #expect(packed.count == 1)
                #expect(packed.first?.strength == strength)
                #expect(packed.first?.type == SpaceWarpKind.scale.rawValue)
            }
        }
    }

    @Test("A zero-scale Mandelbox step must still reset to its origin")
    func preservesZeroScaleMandelboxFeedback() {
        var precedingScale = SpaceWarpOpValue(kind: .scale)
        precedingScale.strength = 2
        var recurrence = SpaceWarpOpValue(kind: .mandelboxStep)
        recurrence.strength = 0

        // The preceding scale changes the point; the zero-scale recurrence then
        // restores p₀ and its derivative. Dropping it would leave the scaled point.
        let packed = packedOps(cSpaceWarpStack(from: [precedingScale, recurrence]))
        #expect(packed.map(\.type) == [SpaceWarpKind.scale.rawValue,
                                      SpaceWarpKind.mandelboxStep.rawValue])
        #expect(packed.last?.strength == 0)
    }

    @Test("Nearby radial parameters and twist axes never erase authored steps")
    func preservesApproximateMatchesAndDistanceBounds() {
        for kind in [SpaceWarpKind.shells, .scaleRepeat] {
            var first = SpaceWarpOpValue(kind: kind)
            first.strength = 1
            var second = first
            second.id = UUID()
            #expect(SpaceWarpStackSimplifier.simplify([first, second]) == [first, second])
            second.p1 = first.p1.nextUp
            #expect(SpaceWarpStackSimplifier.simplify([first, second]) == [first, second])
            first.strength = Float(1).nextDown
            #expect(SpaceWarpStackSimplifier.simplify([first, second]) == [first, second])
        }

        var first = SpaceWarpOpValue(kind: .twist)
        first.strength = 0.6
        first.axis = SIMD3(0, 1, 0)
        var second = first
        second.id = UUID()
        // Even exact parallel twists accumulate two different DE bounds from a
        // single summed twist; a near-parallel axis also changes the point map.
        for axis in [SIMD3<Float>(0, 2, 0), SIMD3<Float>(0.001, 1, 0)] {
            second.axis = axis
            #expect(SpaceWarpStackSimplifier.simplify([first, second]) == [first, second])
        }
    }

    @Test("Mirror fusion never crosses repeat-group boundaries")
    func mirrorFusionKeepsGroupBoundaries() {
        let first = groupedOp(.mirror, groupID: UUID(), iterations: 2, mode: .repeatOutput)
        let second = groupedOp(.mirror, groupID: UUID(), iterations: 4, mode: .repeatOutput)
        let packed = packedOps(cSpaceWarpStack(from: [first, second]))
        #expect(packed.count == 2)
        #expect(packed.first?.groupControl == Int32(1 | (2 << 8)))
        #expect(packed.last?.groupControl == Int32(1 | (4 << 8)))
    }

    @MainActor
    @Test("Bypassing a group removes its work and preserves its child switches across a scene reload")
    func bypassGroup() throws {
        let settings = RenderSettings()
        var group = warpGroup([warpOp(.mirror), warpOp(.scale, strength: 1), warpOp(.twist)],
                              iterations: 3, mode: .mandelboxRecurrence)
        group[0].isEnabled = false
        let cache = ControlStateStore(renderSettings: settings)
        try settings.withPersistenceSuppressed {
            cache.replaceSpaceWarpStack(group)
            let budget = try #require(cache.transformGroupBudgets.first)
            let initial = settings.snapshot()
            #expect(initial.spaceWarpStack.count == 2)
            #expect(budget.workPerSample == 6)
            let revision = cache.spaceWarpStructureRevision

            var off = group
            for index in off.indices { off[index].groupEnabled = false }
            cache.replaceSpaceWarpStack(off)
            #expect(cache.spaceWarpStructureRevision > revision)
            #expect(!cache.showsActivityDot(for: .route(.shape(.transformations))))
            #expect(cache.transformGroupBudgets.isEmpty)
            #expect(settings.snapshot().spaceWarpTypeMask == 0)
            #expect(settings.snapshot().spaceWarpStack.count == 0)
            cache.setTransformGroupIterations(8, for: budget)
            #expect(settings.spaceWarpStack == off)

            let preset = FractalPreset.fromSettings(settings, name: "Bypass")
            let decoded = try JSONDecoder().decode(FractalPreset.self, from: JSONEncoder().encode(preset))
            #expect(decoded.spaceWarpOps == off)
            #expect(decoded.sceneState?.space.warpStack == off)
            #expect(SceneContentsSummary(decoded).transforms.isEmpty)
            #expect(SceneContentsSummary(decoded).stepsPerSample == 0)
            #expect(SceneContentsSummary.sceneNames(using: .twist, in: [decoded]).isEmpty)
            var restored = try #require(decoded.sceneState?.space.warpStack)
            for index in restored.indices { restored[index].groupEnabled = nil }
            cache.replaceSpaceWarpStack(restored)
            #expect(settings.spaceWarpStack == group)
            #expect(cache.showsActivityDot(for: .route(.shape(.transformations))))
            #expect(cache.transformGroupBudgets.first?.workPerSample == 6)
            let packed = settings.snapshot().spaceWarpStack
            #expect(packedOps(packed).map(\.type) == [SpaceWarpKind.scale.rawValue, SpaceWarpKind.twist.rawValue])
            #expect(packed.ops.0.groupControl == initial.spaceWarpStack.ops.0.groupControl)
        }
    }

    @Test("A bypassed group exposes a leading repeat without changing its authored slot")
    func bypassBeforeRepeat() throws {
        let steps = warpGroup([warpOp(.mirror), warpOp(.twist)], iterations: 3) + [warpOp(.scaleRepeat)]
        let data = try JSONEncoder().encode(steps)
        #expect(!String(decoding: data, as: UTF8.self).contains("groupEnabled"))
        var stack = try JSONDecoder().decode([SpaceWarpOpValue].self, from: data)
        #expect(stack.allSatisfy { $0.isEffectivelyEnabled })
        #expect(RenderSettings.leadingRepeatSlot(in: stack) == nil)
        // An external scene might specify the switch only on the first
        // member or accidentally leave a switch on an ungrouped step.
        stack[0].groupEnabled = false
        stack[2].groupEnabled = false
        stack = stack.normalizingGroupContiguity()
        #expect(stack.map(\.groupEnabled) == [false, false, nil])
        #expect(RenderSettings.leadingRepeatSlot(in: stack) == 2)
        #expect(spaceWarpTypeMask(stack) == 1 << SpaceWarpKind.scaleRepeat.rawValue)
        var packer = SpaceWarpStackPacker()
        let packed = packer.pack(stack)
        #expect(packed.count == 1)
        #expect(packed.ops.0.groupControl == 0)
        #expect(packer.packedSlotMap[0]?.index == nil)
        #expect(packer.packedSlotMap[1]?.index == nil)
        #expect(packer.packedSlotMap[2]?.index == 0)
    }

    @MainActor
    @Test("Quality exposes only groups with work, including one-pass feedback")
    func activeGroupBudgets() throws {
        let settings = RenderSettings()
        let cache = ControlStateStore(renderSettings: settings)
        var disabled = warpGroup([warpOp(.scale)], iterations: 4)
        disabled[0].isEnabled = false
        let skipped = warpGroup([warpOp(.scale, strength: 1)], iterations: 2)
        cache.replaceSpaceWarpStack([warpOp(.twist)] + disabled + skipped)
        #expect(cache.transformGroupBudgets.isEmpty)

        let mirrors = warpGroup([warpOp(.mirror), warpOp(.mirror)], iterations: 3)
        let feedback = warpGroup([warpOp(.scale, strength: 1)], iterations: 1, mode: .mandelboxRecurrence)
        cache.replaceSpaceWarpStack(cache.spaceWarpStack + mirrors + feedback)
        let groups = cache.transformGroupBudgets
        #expect(groups.map(\.passes) == [3, 1])
        #expect(groups.map(\.steps) == [1, 1])
        #expect(groups.map(\.addsInput) == [false, true])
        #expect(groups.map(\.workPerSample).reduce(0, +) + 1 == SpaceWarpStackSimplifier.stepsPerSample(settings.spaceWarpStack))

        cache.updateSpaceWarpOp(id: disabled[0].id) { $0.isEnabled = true }
        cache.updateSpaceWarpOp(id: skipped[0].id) { $0.strength = 2 }
        #expect(cache.transformGroupBudgets.map(\.passes) == [4, 2, 3, 1])
    }

    @MainActor
    @Test("Group iteration edits affect one loop, survive reload and preserve the formula budget",
          arguments: [FractalModelType.constructionPrimitive, .mandelbox])
    func editGroupBudget(type: FractalModelType) throws {
        let settings = RenderSettings()
        var folds = warpGroup([warpOp(.mirror), warpOp(.mengerFold), warpOp(.scale, strength: 3)], iterations: 6)
        folds[0].isEnabled = false
        folds[0].groupName = "Sponge"
        let tail = warpGroup([warpOp(.scale, strength: -0.2)], iterations: 1, mode: .mandelboxRecurrence)
        settings.withPersistenceSuppressed {
            settings.fractalType = type
            settings.baseFractalIterations = 12
            settings.spaceWarpStack = folds + tail
        }
        let cache = ControlStateStore(renderSettings: settings)
        let group = try #require(cache.transformGroupBudgets.first)
        #expect(group.name == "Sponge")
        #expect(group.workPerSample == 12)
        let revision = cache.spaceWarpStructureRevision
        let initial = packedOps(settings.snapshot().spaceWarpStack)
        cache.setTransformGroupIterations(0, for: group)
        #expect(cache.transformGroupBudgets.map(\.passes) == [1, 1])
        cache.setTransformGroupIterations(100, for: group)
        #expect(cache.transformGroupBudgets.first?.passes == Int(kMaxSpaceWarpGroupIterations))
        cache.setTransformGroupIterations(4, for: group)
        for index in folds.indices { folds[index].groupIterations = 4 }
        #expect(cache.spaceWarpStructureRevision > revision)
        #expect(cache.spaceWarpStack == folds + tail)
        #expect(settings.spaceWarpStack == cache.spaceWarpStack)
        #expect(settings.baseFractalIterations == 12)
        let packed = packedOps(settings.snapshot().spaceWarpStack)
        #expect(packed.first?.groupControl == Int32(2 | (4 << 8)))
        #expect(packed.last?.groupControl == initial.last?.groupControl)

        let preset = FractalPreset.fromSettings(settings, name: "Quality")
        let decoded = try JSONDecoder().decode(FractalPreset.self, from: JSONEncoder().encode(preset))
        let reopened = RenderSettings()
        decoded.apply(to: reopened, scope: .session)
        #expect(reopened.spaceWarpStack == folds + tail)
    }

    @MainActor
    @Test("An old Quality control follows a reordered group but cannot edit a locked or replaced scene")
    func staleGroupBudget() throws {
        let settings = RenderSettings()
        let folds = warpGroup([warpOp(.mengerFold), warpOp(.scale)], iterations: 2)
        settings.spaceWarpStack = folds
        let cache = ControlStateStore(renderSettings: settings)
        let group = try #require(cache.transformGroupBudgets.first)
        let standalone = warpOp(.bend)
        settings.spaceWarpStack = [standalone] + folds
        cache.setTransformGroupIterations(5, for: group)
        #expect(settings.spaceWarpStack.first == standalone)
        #expect(settings.spaceWarpStack.last?.groupIterations == 5)
        settings.setSpaceWarpInteractionAccess(allowsUnmapped: false, mappedKindIDs: [SpaceWarpKind.scale.rawValue])
        cache.setTransformGroupIterations(6, for: group)
        #expect(settings.spaceWarpStack.last?.groupIterations == 5)
        settings.setSpaceWarpInteractionAccess(allowsUnmapped: true, mappedKindIDs: [])
        settings.withSceneReplacement { settings.spaceWarpStack = folds }
        cache.setTransformGroupIterations(8, for: group)
        #expect(settings.spaceWarpStack == folds)
    }

    @Test("Cached snapshots follow slider, enable and audio edits that change packed count")
    func cachedSnapshotsFollowLiveStackEdits() {
        let settings = RenderSettings()
        settings.setSpaceWarpInteractionAccess(allowsUnmapped: true, mappedKindIDs: [])
        let groupID = UUID()
        var first = groupedOp(.mirror, groupID: groupID, iterations: 3, mode: .repeatOutput)
        var second = groupedOp(.mirror, groupID: groupID, iterations: 3, mode: .repeatOutput)
        var trailingScale = SpaceWarpOpValue(kind: .scale)
        trailingScale.strength = -2

        func expectSnapshot(groupStrengths: [Float]) {
            // Read twice so both cache rebuild and cache-hit snapshots are checked.
            for _ in 0..<2 {
                let packed = packedOps(settings.snapshot().spaceWarpStack)
                #expect(packed.count == groupStrengths.count + 1)
                #expect(packed.dropLast().map(\.strength) == groupStrengths)
                #expect(packed.last?.type == SpaceWarpKind.scale.rawValue)
                #expect(packed.last?.strength == -2)
                let marker = groupStrengths.isEmpty ? 0 : groupStrengths.count | (3 << 8)
                #expect(packed.first?.groupControl == Int32(marker))
            }
        }

        settings.spaceWarpStack = [first, second, trailingScale]
        expectSnapshot(groupStrengths: [1])
        first.strength = 0.5
        settings.spaceWarpStack = [first, second, trailingScale]
        expectSnapshot(groupStrengths: [0.5, 1])
        first.strength = 0
        settings.spaceWarpStack = [first, second, trailingScale]
        expectSnapshot(groupStrengths: [1])
        second.isEnabled = false
        settings.spaceWarpStack = [first, second, trailingScale]
        expectSnapshot(groupStrengths: [])
        first.strength = 1
        second.isEnabled = true
        settings.spaceWarpStack = [first, second, trailingScale]
        expectSnapshot(groupStrengths: [1])

        settings.setSpaceWarpAudioOffsets([SpaceWarpFieldKey(slot: 0, field: .strength): -0.5])
        expectSnapshot(groupStrengths: [0.5, 1])
        settings.setSpaceWarpAudioOffsets([:])
        expectSnapshot(groupStrengths: [1])
        #expect(settings.spaceWarpStack == [first, second, trailingScale])
    }

    @Test("Cached operand baking matches a fresh pack across modulation and layout changes")
    func bakedOperandsFollowLiveFields() {
        let settings = RenderSettings()
        var authored = warpGroup([warpOp(.coxeter), warpOp(.ripple)], iterations: 3)
        authored.append(warpOp(.scaleRepeat))
        settings.spaceWarpStack = authored

        func check(_ offsets: [SpaceWarpFieldKey: Float]) {
            settings.setSpaceWarpAudioOffsets(offsets)
            var effective = authored
            for (key, delta) in offsets { effective[key.slot].applyAudioDelta(delta, field: key.field) }
            var fresh = cSpaceWarpStack(from: effective)
            var cached = settings.snapshot().spaceWarpStack
            let exact = withUnsafeBytes(of: &fresh) { expected in
                withUnsafeBytes(of: &cached) { expected.elementsEqual($0) }
            }
            #expect(exact)
        }

        check([:])
        for field in [SpaceWarpField.strength, .param1, .param2, .axisZ] {
            check([SpaceWarpFieldKey(slot: 0, field: field): -0.7])
        }
        check([SpaceWarpFieldKey(slot: 1, field: .param2): 90])
        check([SpaceWarpFieldKey(slot: 1, field: .param2): -45])
        check([SpaceWarpFieldKey(slot: 0, field: .strength): -1,
               SpaceWarpFieldKey(slot: 1, field: .axisX): 0.6,
               SpaceWarpFieldKey(slot: 2, field: .param1): 0.2])
        check([:])
        authored.reverse()
        authored[2] = warpOp(.offsetFold, axis: SIMD3(-0.0, 0.3, -0.5))
        settings.spaceWarpStack = authored
        check([:])
        authored[2].axis.x = 0
        settings.spaceWarpStack = authored
        check([:])
    }

    @Test("A recurrence retains zero-strength children and its feedback marker")
    func recurrenceSliderAtZeroKeepsFeedback() {
        let settings = RenderSettings()
        let groupID = UUID()
        var children = [SpaceWarpKind.boxFold, .sphereFold, .scale].map {
            groupedOp($0, groupID: groupID, iterations: 6)
        }
        let strengths: [Float] = [1, 0, -0.00005]
        for strength in strengths {
            for index in children.indices { children[index].strength = strength }
            settings.spaceWarpStack = children
            let packed = packedOps(settings.snapshot().spaceWarpStack)
            #expect(packed.count == 3)
            #expect(packed.map(\.strength) == Array(repeating: strength, count: 3))
            #expect(packed.first?.groupControl == Int32(3 | (6 << 8) | (1 << 16)))
        }
    }

    // MARK: - Seed-aware authoring

    @Test("Suggested variations are deterministic, bounded and keep their motif")
    func recipeVariationsKeepAuthoredStructure() throws {
        let eligible = Set(SpaceWarpKind.allCases)
        for recipe in WarpCatalog.recipes {
            let seed = try #require(recipe.compatibleSeeds.first)
            let first = try #require(recipe.suggestedStack(
                for: seed, size: 1, variation: 42, eligibleKinds: eligible
            ))
            var second = try #require(recipe.suggestedStack(
                for: seed, size: 1, variation: 42, eligibleKinds: eligible
            ))
            let baseline = try #require(recipe.suggestedStack(
                for: seed, size: 1, variation: 0, eligibleKinds: eligible
            ))
            #expect(Set(first.map(\.id)).isDisjoint(with: Set(second.map(\.id))))
            for index in second.indices { second[index].id = first[index].id }
            #expect(first == second)
            #expect(first.map(\.type) == baseline.map(\.type))
            #expect(first.map(\.axis) == baseline.map(\.axis))
            #expect(WarpRecipe.operationCount(first) <= WarpCatalog.suggestedOperationBudget)
            for parameter in recipe.parameterRanges {
                let op = first[parameter.operationIndex]
                let value: Float
                switch parameter.field {
                case .strength: value = op.strength
                case .param1: value = op.p1
                case .param2: value = op.p2
                case .axisX: value = op.axis.x
                case .axisY: value = op.axis.y
                case .axisZ: value = op.axis.z
                }
                #expect(parameter.range.contains(value))
                #expect(op.kind.range(for: parameter.field).contains(value))
            }
        }
    }

    @Test("Suggestions require compatible seeds, eligible kinds and an executed-step budget")
    func recipeSuggestionsRespectEligibilityAndBudget() throws {
        let eligible = Set(SpaceWarpKind.allCases)
        let recipe = try #require(WarpCatalog.recipes.first { $0.id.rawValue == "core.menger-blocks" })
        #expect(recipe.suggestedStack(for: .box, size: 1, variation: 0,
                                     eligibleKinds: eligible, operationBudget: 4) != nil)
        #expect(recipe.suggestedStack(for: .box, size: 1, variation: 0,
                                     eligibleKinds: eligible, operationBudget: 3) == nil)
        #expect(recipe.suggestedStack(for: .box, size: 1, variation: 0,
                                     eligibleKinds: eligible.subtracting([.scale])) == nil)
        #expect(recipe.suggestedStack(for: .sphere, size: 1, variation: 0,
                                     eligibleKinds: eligible) == nil)
        #expect(recipe.suggestedStack(for: .box, size: .nan, variation: 0,
                                     eligibleKinds: eligible) == nil)
        #expect(WarpCatalog.suggestedRecipes(for: .box, size: 30, eligibleKinds: eligible).isEmpty)
        #expect(WarpCatalog.suggestedRecipes(for: .mandelboxSeed, size: 1,
                                             eligibleKinds: eligible).isEmpty)
        #expect(!WarpCatalog.suggestedRecipes(for: .torus, size: 1, secondarySize: 0.25,
                                              eligibleKinds: eligible).isEmpty)
        #expect(WarpCatalog.suggestedRecipes(for: .torus, size: 1, secondarySize: 2,
                                             eligibleKinds: eligible).isEmpty)
        #expect(WarpCatalog.suggestedRecipes(for: .capsule, size: 1, secondarySize: .nan,
                                             eligibleKinds: eligible).isEmpty)

        let repeated = WarpRecipe(id: "test.repeated", "Repeated", icon: "repeat", blurb: "",
                                  compatibleSeeds: [.box]) {
            warpGroup([warpOp(.mirror), warpOp(.twist)], iterations: 3)
        }
        // Two stored operators execute six times: the four-step budget rejects it.
        #expect(repeated.suggestedStack(for: .box, size: 1, variation: 0,
                                       eligibleKinds: eligible) == nil)
        let overCap = WarpRecipe(id: "test.over-cap", "Over cap", icon: "repeat", blurb: "",
                                 compatibleSeeds: [.box]) {
            (0...Int(kMaxSpaceWarpOps)).map { _ in warpOp(.mirror) }
        }
        #expect(overCap.suggestedStack(for: .box, size: 1, variation: 0,
                                      eligibleKinds: eligible, operationBudget: .max) == nil)
    }

    @MainActor
    @Test("Applying suggestions preserves the seed and dimensions and rejects stale cards")
    func applyingRecipePreservesUserState() throws {
        let settings = RenderSettings()
        let eligible = Set(SpaceWarpKind.allCases)
        let recipe = try #require(WarpCatalog.recipes.first { $0.id.rawValue == "core.menger-blocks" })
        settings.withPersistenceSuppressed {
            settings.fractalType = .constructionPrimitive
            var params = FractalPrimitiveKind.box.bundledFormulaParams
            FormulaCatalog.setParam(&params, index: 1, value: 1.1)
            FormulaCatalog.setParam(&params, index: 2, value: 0.23)
            settings.formulaParams = params
            settings.position = SIMD3(0.2, -0.4, 0.6)
            settings.maxRaySteps = 128
            settings.colorMix = 0.37
            let before = settings.snapshot()
            let cache = ControlStateStore(renderSettings: settings)
            #expect(!PrimitiveTransformSuggestions.apply(
                recipe, to: cache, expectedSeed: .box, variation: 7,
                eligibleKinds: eligible.subtracting([.scale])
            ))
            #expect(settings.spaceWarpStack.isEmpty)
            #expect(settings.fractalType == before.fractalType)
            #expect(FormulaCatalog.getParam(settings.formulaParams, index: 1) == 1.1)
            #expect(FormulaCatalog.getParam(settings.formulaParams, index: 2) == 0.23)
            #expect(PrimitiveTransformSuggestions.apply(recipe, to: cache, expectedSeed: .box,
                                                        variation: 7, eligibleKinds: eligible))
            #expect(settings.spaceWarpStack.count == 4)
            #expect(cache.spaceWarpStack == settings.spaceWarpStack)
            #expect(settings.fractalType == before.fractalType)
            for index in 0..<25 {
                #expect(FormulaCatalog.getParam(settings.formulaParams, index: index)
                        == FormulaCatalog.getParam(before.formulaParams, index: index))
            }
            #expect(settings.position == before.position)
            #expect(settings.maxRaySteps == before.maxRaySteps)
            #expect(settings.colorMix == before.colorMix)

            let applied = settings.spaceWarpStack
            #expect(!PrimitiveTransformSuggestions.apply(recipe, to: cache, expectedSeed: .box,
                                                         variation: 8, eligibleKinds: eligible))
            #expect(settings.spaceWarpStack == applied)

            cache.replaceSpaceWarpStack([])
            // Render state changes before the low-rate UI mirror catches up.
            settings.spaceWarpStack = [warpOp(.bend)]
            let authored = settings.spaceWarpStack
            #expect(cache.spaceWarpStack.isEmpty)
            #expect(!PrimitiveTransformSuggestions.apply(recipe, to: cache, expectedSeed: .box,
                                                         variation: 8, eligibleKinds: eligible))
            #expect(settings.spaceWarpStack == authored)
            settings.spaceWarpStack = []
            settings.formulaParams = FractalPrimitiveKind.sphere.bundledFormulaParams
            #expect(!PrimitiveTransformSuggestions.apply(recipe, to: cache, expectedSeed: .box,
                                                         variation: 8, eligibleKinds: eligible))
            #expect(settings.spaceWarpStack.isEmpty)
            #expect(FractalPrimitiveKind(rawSelector: FormulaCatalog.getParam(
                settings.formulaParams, index: 0
            )) == .sphere)
        }
    }

    // MARK: - normalizingGroupContiguity

    @Test("Split group heals: the later fragment becomes its own group")
    func healsSplitGroupIntoIndependentFragments() {
        let groupID = UUID()
        let stack = [
            groupedOp(.boxFold, groupID: groupID),
            SpaceWarpOpValue(kind: .twist),
            groupedOp(.sphereFold, groupID: groupID),
        ]

        let healed = stack.normalizingGroupContiguity()

        #expect(groupRunsAreContiguous(healed))
        // The first run keeps its file identity; only the orphaned fragment re-mints.
        #expect(healed[0].groupID == groupID)
        #expect(healed[1].groupID == nil)
        #expect(healed[2].groupID != nil)
        #expect(healed[2].groupID != groupID)
        // Healing renames groups — it must never reorder, drop, or edit the ops.
        #expect(healed.map(\.id) == stack.map(\.id))
        #expect(healed.map(\.kind) == stack.map(\.kind))
        #expect(healed[2].groupIterations == stack[2].groupIterations)
        #expect(healed[2].groupMode == stack[2].groupMode)
    }

    @Test("Every fragment re-mints independently — the heal cannot re-split itself")
    func healsEachFragmentToItsOwnGroup() {
        let groupID = UUID()
        let stack = [
            groupedOp(.boxFold, groupID: groupID),
            SpaceWarpOpValue(kind: .twist),
            groupedOp(.sphereFold, groupID: groupID),
            SpaceWarpOpValue(kind: .bend),
            groupedOp(.scale, groupID: groupID),
        ]

        let healed = stack.normalizingGroupContiguity()

        #expect(groupRunsAreContiguous(healed))
        // [G, x, G, y, G] must yield THREE distinct groups — a shared replacement
        // id would leave the last two fragments non-contiguous again.
        let runIDs = [healed[0].groupID, healed[2].groupID, healed[4].groupID].compactMap { $0 }
        #expect(Set(runIDs).count == 3)
    }

    @Test("Interleaved groups heal without touching each first run")
    func healsInterleavedGroups() {
        let groupA = UUID()
        let groupB = UUID()
        let stack = [
            groupedOp(.boxFold, groupID: groupA),
            groupedOp(.sphereFold, groupID: groupB),
            groupedOp(.scale, groupID: groupA),
            groupedOp(.twist, groupID: groupB),
        ]

        let healed = stack.normalizingGroupContiguity()

        #expect(groupRunsAreContiguous(healed))
        #expect(healed[0].groupID == groupA)
        #expect(healed[1].groupID == groupB)
        #expect(healed[2].groupID != groupA)
        #expect(healed[3].groupID != groupB)
    }

    @Test("Well-formed stacks pass through byte-identical")
    func leavesWellFormedStacksUntouched() {
        let groupID = UUID()
        let stack = [
            groupedOp(.boxFold, groupID: groupID),
            groupedOp(.sphereFold, groupID: groupID),
            groupedOp(.scale, groupID: groupID),
            SpaceWarpOpValue(kind: .twist),
            groupedOp(.kaleidoscope, groupID: UUID(), iterations: 2, mode: .repeatOutput),
        ]

        #expect(stack.normalizingGroupContiguity() == stack)
        #expect([SpaceWarpOpValue]().normalizingGroupContiguity().isEmpty)
    }

    @Test("A multi-op fragment stays one group after healing")
    func keepsFragmentOpsTogether() {
        let groupID = UUID()
        let stack = [
            groupedOp(.boxFold, groupID: groupID),
            SpaceWarpOpValue(kind: .twist),
            groupedOp(.sphereFold, groupID: groupID),
            groupedOp(.scale, groupID: groupID),
        ]

        let healed = stack.normalizingGroupContiguity()

        #expect(groupRunsAreContiguous(healed))
        #expect(healed[2].groupID == healed[3].groupID)
        #expect(healed[2].groupID != groupID)
    }

    // MARK: - Decode choke points

    @Test("SceneState decode heals a split group in the canonical warp stack")
    func sceneStateDecodeHealsSplitGroups() throws {
        let groupID = UUID()
        var state = SceneState()
        state.space.warpStack = [
            groupedOp(.boxFold, groupID: groupID),
            SpaceWarpOpValue(kind: .twist),
            groupedOp(.sphereFold, groupID: groupID),
        ]

        let decoded = try JSONDecoder().decode(SceneState.self,
                                               from: try JSONEncoder().encode(state))

        #expect(groupRunsAreContiguous(decoded.space.warpStack))
        #expect(decoded.space.warpStack.map(\.id) == state.space.warpStack.map(\.id))
        #expect(decoded.space.warpStack[0].groupID == groupID)
        #expect(decoded.space.warpStack[2].groupID != groupID)
    }

    @Test("Preset decode heals both the canonical and the legacy flat warp lanes")
    func presetDecodeHealsBothWarpLanes() throws {
        let groupID = UUID()
        let split = [
            groupedOp(.boxFold, groupID: groupID),
            SpaceWarpOpValue(kind: .twist),
            groupedOp(.sphereFold, groupID: groupID),
        ]
        let source = RenderSettings()
        source.withPersistenceSuppressed {
            source.spaceWarpStack = split
        }
        let preset = FractalPreset.fromSettings(source, name: "Split Group")

        let decoded = try JSONDecoder().decode(FractalPreset.self,
                                               from: try JSONEncoder().encode(preset))

        #expect(groupRunsAreContiguous(decoded.spaceWarpOps ?? []))
        #expect(groupRunsAreContiguous(decoded.sceneState?.space.warpStack ?? []))
        #expect(decoded.spaceWarpOps?.count == split.count)

        // End to end: applying the decoded preset must hand the editor a stack
        // that satisfies its contiguity invariant, with nothing lost or reordered.
        let destination = RenderSettings()
        decoded.apply(to: destination, includePerformance: false, scope: .session)
        #expect(groupRunsAreContiguous(destination.spaceWarpStack))
        #expect(destination.spaceWarpStack.map(\.kind) == split.map(\.kind))
        #expect(destination.spaceWarpStack.map(\.id) == split.map(\.id))
    }
    // MARK: - FC_WARP_TYPE_MASK

    /// A scene pipeline compiles out every warp kernel whose bit is missing
    /// from the authored mask, so a packed op outside the mask would silently
    /// render as identity. The mask must cover whatever the packer emits, for
    /// any slider / audio state.
    @Test("The authored type mask covers every packed stack, including audio-modulated ones")
    func typeMaskCoversPackedStack() {
        var state: UInt64 = 0x9E3779B97F4A7C15
        func next(_ bound: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(bound))
        }
        func unit() -> Float { Float(next(10_001)) / 10_000 }
        let kinds = SpaceWarpKind.allCases
        let known = kinds.reduce(Int32(1) << kSpaceWarpTypeMaskGroupBit) { $0 | 1 << $1.rawValue }
        let fields: [SpaceWarpField] = [.strength, .param1, .param2, .axisX, .axisY, .axisZ]
        for _ in 0..<400 {
            var authored: [SpaceWarpOpValue] = []
            while authored.count < 1 + next(10) {
                var run = (0..<(1 + next(3))).map { _ -> SpaceWarpOpValue in
                    var op = SpaceWarpOpValue(kind: kinds[next(kinds.count)])
                    let range = op.kind.strengthRange
                    // Bias toward the values the simplifier treats as identity.
                    switch next(4) {
                    case 0: op.strength = 0
                    case 1: op.strength = 1
                    default: op.strength = range.lowerBound + (range.upperBound - range.lowerBound) * unit()
                    }
                    op.isEnabled = next(5) != 0
                    return op
                }
                if next(3) == 0 {
                    run = warpGroup(run, iterations: 1 + next(4),
                                    mode: next(2) == 0 ? .repeatOutput : .mandelboxRecurrence)
                }
                authored += run
            }
            let mask = spaceWarpTypeMask(authored)
            #expect(mask & ~known == 0)
            for op in authored where !op.isEnabled {
                let others = authored.contains { $0.isEnabled && $0.type == op.type }
                #expect(others || mask & (1 << op.type) == 0)
            }

            var modulated = authored
            for index in modulated.indices where next(2) == 0 {
                modulated[index].applyAudioDelta((unit() - 0.5) * 4, field: fields[next(fields.count)])
            }
            #expect(spaceWarpTypeMask(modulated) == mask, "audio motion must not change the pipeline key")
            for stack in [authored, modulated] {
                let packed = cSpaceWarpStack(from: stack)
                let packedMask = spaceWarpTypeMask(packed: packed)
                #expect(packedMask & ~mask == 0,
                        "packed mask \(String(packedMask, radix: 2)) escapes authored mask \(String(mask, radix: 2))")
            }
        }
    }

    @Test("The type mask is part of the pipeline identity and matches the preset prewarm key")
    func typeMaskKeysThePipeline() {
        let settings = RenderSettings()
        settings.withPersistenceSuppressed {
            settings.spaceWarpStack = [SpaceWarpOpValue(kind: .twist)]
            let twist = settings.snapshot()
            #expect(twist.spaceWarpTypeMask == 1 << SpaceWarpKind.twist.rawValue)
            let twistIdentity = FragmentPipelineIdentity(settings: twist, iterations: 10, neon: false)
            #expect(twistIdentity.cacheKey.hasSuffix("_WM1"))
            #expect(FractalPreset.fromSettings(settings, name: "Twist").pipelineCacheKey.hasSuffix("_WM1"))

            // A slider at its identity value empties the packed stack but must
            // not move the mask (the key may not depend on live values).
            var silent = SpaceWarpOpValue(kind: .twist)
            silent.strength = 0
            settings.spaceWarpStack = [silent]
            let silentFrame = settings.snapshot()
            #expect(silentFrame.spaceWarpStack.count == 0)
            #expect(silentFrame.spaceWarpTypeMask == twist.spaceWarpTypeMask)
            #expect(FragmentPipelineIdentity(settings: silentFrame, iterations: 10, neon: false).cacheKey == twistIdentity.cacheKey)
            var silentPreset = FractalPreset.fromSettings(settings, name: "Silent twist")
            silentPreset.spaceWarpOps = nil // only the canonical scene supplies the stack
            #expect(FragmentPipelineIdentity(preset: silentPreset).spaceWarp)
            #expect(FragmentPipelineIdentity(preset: silentPreset).warpTypeMask == twist.spaceWarpTypeMask)

            settings.spaceWarpStack = warpGroup([SpaceWarpOpValue(kind: .boxFold),
                                                 SpaceWarpOpValue(kind: .sphereFold),
                                                 SpaceWarpOpValue(kind: .scale)], iterations: 3)
            let grouped = settings.snapshot()
            #expect(grouped.spaceWarpTypeMask
                    == (1 << 3) | (1 << 4) | (1 << 15) | (1 << kSpaceWarpTypeMaskGroupBit))
            let groupedIdentity = FragmentPipelineIdentity(settings: grouped, iterations: 10, neon: false)
            #expect(groupedIdentity != twistIdentity)
            #expect(groupedIdentity.cacheKey != twistIdentity.cacheKey)

            settings.spaceWarpStack = []
            #expect(settings.snapshot().spaceWarpTypeMask == 0)
        }
    }
}
