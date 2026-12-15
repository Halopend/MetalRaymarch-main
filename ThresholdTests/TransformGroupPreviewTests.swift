import Foundation
import Testing
import simd
@testable import Threshold

@Suite("Individual and saved group grid previews")
struct TransformGroupPreviewTests {
    @Test("One preview opens at a time, even when a saved group and a stack item share a UUID")
    @MainActor
    func inlineSelection() throws {
        let selection = TransformPreviewSelection()
        let id = UUID()
        let original = try #require(TransformGroupGrid(result: TransformGroupGrid.input))
        let scaled = try #require(TransformGroupGrid(result: TransformGroupGrid.input.map { $0 * 2 }))

        selection.toggle(.operation(id), grid: original)
        #expect(selection.active == .operation(id))
        #expect(selection.grid?.unchanged == true)
        selection.toggle(.saved(id), grid: scaled)
        #expect(selection.active == .saved(id))
        #expect(selection.grid?.result == scaled.result)
        selection.toggle(.saved(id), grid: scaled)
        #expect(selection.active == nil)
        #expect(selection.grid == nil)
    }

    @Test("Only the active preview can refresh or close when a render completes")
    @MainActor
    func inlineRenderUpdates() throws {
        let selection = TransformPreviewSelection()
        let catalog = TransformPreviewID.catalog(.inversion)
        let system = TransformPreviewID.system(.sphericalInversion)
        let original = try #require(TransformGroupGrid(result: TransformGroupGrid.input))
        let edited = try #require(TransformGroupGrid(result: TransformGroupGrid.input.map { $0 * 0.5 }))

        selection.toggle(catalog, grid: original)
        selection.toggle(system, grid: original)
        selection.update(system, grid: edited)
        #expect(selection.active == system)
        #expect(selection.grid?.result == edited.result)

        selection.update(catalog, grid: original)
        selection.update(catalog, grid: nil)
        #expect(selection.active == system)
        #expect(selection.grid?.result == edited.result)

        selection.update(system, grid: nil)
        selection.update(system, grid: original)
        #expect(selection.active == nil)
        #expect(selection.grid == nil)
    }

    @Test("Every catalog default has a finite, nontrivial preview matching its new stack entry")
    func catalog() async throws {
        let renderer = TransformGroupPreviewRenderer.shared
        for kind in SpaceWarpKind.allCases {
            let op = SpaceWarpOpValue(kind: kind)
            let grid = await renderer.grid(for: .single(op))
            let preview = try #require(grid, "\(kind)")
            #expect(!preview.unchanged, "\(kind)")
            #expect(preview.result.allSatisfy { simd_length_squared($0).isFinite }, "\(kind)")
            let inserted = await renderer.grid(for: [SpaceWarpOpValue(kind: kind)])
            #expect(inserted?.result == preview.result, "\(kind)")
        }
    }

    @Test("A child shows its own settings exactly once, without its parent's feedback")
    func childPreview() async throws {
        let steps = warpGroup([warpOp(.scale, strength: 0.5), warpOp(.twist)], iterations: 4,
                              mode: .mandelboxRecurrence)
        var op = steps[0]
        op.groupName = "Repeated"
        let original = op
        let renderer = TransformGroupPreviewRenderer.shared
        let grid = await renderer.grid(for: .single(op), cacheable: false)
        let preview = try #require(grid)
        #expect(preview.result == TransformGroupGrid.input.map { $0 * 0.5 })
        #expect(op == original)
        op.strength = -2
        let edited = await renderer.grid(for: .single(op), cacheable: false)
        #expect(edited?.result == TransformGroupGrid.input.map { $0 * -2 })
        op.isEnabled = false
        let off = await renderer.grid(for: .single(op))
        #expect(off?.unchanged == true)
    }

    @Test("Collapsed previews accumulate one pass in order, then show the entire repeated group")
    func collapsedFlow() async throws {
        let move = SIMD3<Float>(0.25, -0.5, 0.75)
        var group = warpGroup([warpOp(.translate, axis: move), warpOp(.mirror), warpOp(.scale, strength: 2)],
                              iterations: 3, mode: .mandelboxRecurrence)
        group[1].isEnabled = false
        let stages = TransformGroupStage.sequence(for: group)
        let id = try #require(group.first?.groupID)
        #expect(stages.map(\.id) == group.map { .groupStep($0.id) } + [.groupResult(id)])
        #expect(stages.map(\.enabled) == [true, false, true, true])

        let renderer = TransformGroupPreviewRenderer.shared
        let first = await renderer.grid(for: stages[0].source)
        let skipped = await renderer.grid(for: stages[1].source)
        let scaled = await renderer.grid(for: stages[2].source)
        let final = await renderer.grid(for: stages[3].source)
        let actual = await renderer.grid(for: group)
        #expect(first?.result == TransformGroupGrid.input.map { $0 + move })
        #expect(skipped?.result == first?.result)
        #expect(scaled?.result == TransformGroupGrid.input.map { ($0 + move) * 2 })
        #expect(final?.result == actual?.result)
        #expect(final?.result != scaled?.result)

        for index in group.indices { group[index].groupEnabled = false }
        let muted = TransformGroupStage.sequence(for: group)
        #expect(muted.map(\.source) == stages.map(\.source))
        let bypassed = await renderer.grid(for: group)
        #expect(bypassed?.unchanged == true)
    }

    @Test("Changing iterations keeps the collapsed steps stable and updates the final preview")
    func collapsedIterationEdit() async throws {
        var steps = warpGroup([warpOp(.scale, strength: 0.5)], iterations: 1)
        let before = TransformGroupStage.sequence(for: steps)
        steps[0].groupIterations = 3
        let after = TransformGroupStage.sequence(for: steps)
        #expect(before.map(\.id) == after.map(\.id))
        #expect(before.first?.source == after.first?.source)
        let final = try #require(after.last)
        #expect(final.source != before.last?.source)
        let grid = await TransformGroupPreviewRenderer.shared.grid(for: final.source)
        #expect(grid?.result == TransformGroupGrid.input.map { $0 * 0.125 })
    }

    @Test("Even a single pass ends with a separate preview of the complete group")
    func collapsedSinglePass() {
        let steps = [warpOp(.scale, strength: 0.5), warpOp(.twist)]
        let simple = warpGroup(steps, iterations: 1)
        let recurrence = warpGroup(steps, iterations: 1, mode: .mandelboxRecurrence)
        let flow = TransformGroupStage.sequence(for: simple)
        #expect(flow.map(\.source) == [.single(steps[0]), .stack(steps), .stack(simple)])
        #expect(TransformGroupStage.sequence(for: recurrence).last?.source == .stack(recurrence))
        #expect(TransformGroupStage.sequence(for: []).isEmpty)
    }

    @Test("Three steps and their final preview fit together in a narrow group card")
    @MainActor
    func flowWidth() {
        #expect(TransformGroupFlow.columns(count: 4, width: 270) == 4)
        #expect(TransformGroupFlow.columns(count: 4, width: 240) == 4)
        #expect(TransformGroupFlow.columns(count: 4, width: 239) == 2)
        #expect(TransformGroupFlow.columns(count: 6, width: 270) == 3)
        #expect(TransformGroupFlow.columns(count: 6, width: 460) == 6)
    }

    @Test("Julia iteration counts agree with repeated steps and stop when a sample escapes")
    func juliaGrid() async throws {
        let renderer = TransformGroupPreviewRenderer.shared
        let once = warpOp(.juliaStep, strength: 1, p1: -0.75, p2: 0.125)
        var iterated = once
        iterated.strength = 7
        let single = await renderer.grid(for: .single(iterated))
        let group = await renderer.grid(for: warpGroup([once], iterations: 7))
        let points = try #require(single?.result)
        let repeated = try #require(group?.result)
        #expect(zip(points, repeated).allSatisfy { simd_distance($0, $1) < 2e-4 })
        #expect(points.allSatisfy { simd_length_squared($0).isFinite })
        #expect(points.map(\.z) == TransformGroupGrid.input.map(\.z))
        #expect(points.contains { $0.x * $0.x + $0.y * $0.y > 16 })
    }

    @Test("Turning a repeat through zero keeps its grid and reverses its winding")
    func zeroTurnGrids() async throws {
        let renderer = TransformGroupPreviewRenderer.shared
        for kind in [SpaceWarpKind.spiralRepeat, .helicalRepeat] {
            var op = warpOp(kind, strength: 0, p1: 1.5, p2: 0)
            let straight = await renderer.grid(for: .single(op))
            let neutral = try #require(straight)
            #expect(!neutral.unchanged)
            if kind == .spiralRepeat {
                let scaled = await renderer.grid(for: [warpOp(.scaleRepeat, strength: 1, p1: 1.5)])
                let reference = try #require(scaled?.result)
                #expect(zip(neutral.result, reference).allSatisfy { simd_distance($0, $1) < 1e-5 })
            } else {
                #expect(neutral.result.allSatisfy { abs($0.y) <= 0.75 })
            }
            op.strength = -60
            let left = await renderer.grid(for: .single(op))
            op.strength = 60
            let right = await renderer.grid(for: .single(op))
            let a = try #require(left?.result)
            let b = try #require(right?.result)
            #expect(a != b && a != neutral.result && b != neutral.result)
        }
    }

    @Test("Global inversion and shell projection use the live radii and projection blend")
    func globalSystems() async throws {
        let renderer = TransformGroupPreviewRenderer.shared
        var display = DisplayConfig()
        display.sphericalInversionRadius = 1.4
        display.sphereProjectionRadius = 0.9
        display.sphereProjectionBlend = 0.25
        let inverse = await renderer.grid(for: TransformSpaceSystem.sphericalInversion.preview(display))
        let shell = await renderer.grid(for: TransformSpaceSystem.sphereProjection.preview(display))
        let origins = try #require(inverse?.result)
        let projected = try #require(shell?.result)
        let errors = TransformGroupGrid.input.enumerated().map { i, p -> Float in
            let expected = p * (1.4 * 1.4 / max(simd_length_squared(p), 1e-4))
            let partial = p * 0.75 + simd_normalize(p) * 0.9 * 0.25
            return max(simd_distance(origins[i], expected), simd_distance(projected[i], partial))
        }
        #expect(errors.allSatisfy { $0 < 0.00001 })
    }

    @Test("Transform thumbnails receive value edits without rebuilding the stack")
    @MainActor
    func valueObservation() {
        let settings = RenderSettings()
        settings.withPersistenceSuppressed {
            let step = warpOp(.twist)
            settings.spaceWarpStack = [step]
            let cache = ControlStateStore(renderSettings: settings)
            let structure = cache.spaceWarpStructureRevision
            let initial = cache.spaceWarpPreviewRevision
            #expect(cache.updateSpaceWarpOp(id: step.id) { $0.strength = 1.3 })
            #expect(cache.spaceWarpPreviewRevision > initial)
            let edited = cache.spaceWarpPreviewRevision
            settings.spaceWarpStack = [step]
            cache.loadFromSettings()
            #expect(cache.spaceWarpPreviewRevision > edited)
            #expect(cache.spaceWarpStructureRevision == structure)
        }
    }

    @Test("Metal evaluates all grid points in order, skipping disabled steps and keeping the original input")
    func metalGrid() async throws {
        let move = SIMD3<Float>(0.3, -0.4, 0.7)
        var ignored = warpOp(.mirror)
        ignored.isEnabled = false
        let steps = [warpOp(.translate, axis: move), ignored, warpOp(.scale, strength: -1.5)]
        for mode in [SpaceWarpGroupMode.repeatOutput, .mandelboxRecurrence] {
            let ops = warpGroup(steps, iterations: 3, mode: mode)
            let grid = await TransformGroupPreviewRenderer.shared.grid(for: ops)
            let result = try #require(grid?.result)
            let errors = zip(TransformGroupGrid.input, result).map { input, output -> Float in
                var expected = input
                for _ in 0..<3 {
                    expected = (expected + move) * -1.5
                    if mode == .mandelboxRecurrence { expected += input }
                }
                return simd_distance(expected, output)
            }
            #expect(errors.count == TransformGroupGrid.input.count)
            #expect(errors.allSatisfy { $0 < 0.00001 })
        }
    }

    @Test("Grid results follow saved parameters and the optimized Mandelbox path")
    func savedSettings() async throws {
        var steps = warpGroup([warpOp(.boxFold), warpOp(.sphereFold), warpOp(.scale, strength: -2)],
                              iterations: 2, mode: .mandelboxRecurrence)
        let preview = await TransformGroupPreviewRenderer.shared.grid(for: steps)
        let result = try #require(preview?.result)
        let index = TransformGroupGrid.samples / 2
        let input = TransformGroupGrid.input[index]
        var p = input
        for _ in 0..<2 {
            p = simd_clamp(p, SIMD3<Float>(repeating: -1), .one) * 2 - p
            let r2 = simd_length_squared(p)
            let scale = r2 < 1 ? 1 / max(r2, steps[1].p1 * steps[1].p1) : 1
            p = p * scale * -2 + input
        }
        #expect(simd_distance(result[index], p) < 0.00001)
        steps[2].strength = 0.7
        let changed = await TransformGroupPreviewRenderer.shared.grid(for: steps)
        let updated = try #require(changed)
        #expect(updated.result != result)
    }

    @Test("A zero scale collapses the grid to one visible point")
    func collapse() async throws {
        let offset = SIMD3<Float>(0.5, 0.25, 0)
        let steps = warpGroup([warpOp(.scale, strength: 0), warpOp(.translate, axis: offset)], iterations: 1)
        let grid = await TransformGroupPreviewRenderer.shared.grid(for: steps)
        let preview = try #require(grid)
        #expect(preview.collapsedPoint == offset)
        #expect(!preview.unchanged)
    }

    @Test("Disabled and unavailable groups do not get a misleading substitute transform")
    func inactive() async {
        var steps = warpGroup([warpOp(.twist), warpOp(.inversion)], iterations: 4)
        for index in steps.indices { steps[index].isEnabled = false }
        let grid = await TransformGroupPreviewRenderer.shared.grid(for: steps)
        #expect(grid?.result == TransformGroupGrid.input)
        #expect(grid?.unchanged == true)
        #expect(grid?.collapsedPoint == nil)
        steps[0].type = Int32.max
        let unknown = await TransformGroupPreviewRenderer.shared.grid(for: steps)
        #expect(unknown == nil)
    }
}
