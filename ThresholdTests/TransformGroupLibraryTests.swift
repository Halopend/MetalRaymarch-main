import Foundation
import Testing
@testable import Threshold

@MainActor
@Suite("Saved transformation groups")
struct TransformGroupLibraryTests {
    private func sample() throws -> SavedTransformGroup {
        var steps = warpGroup([
            warpOp(.boxFold, strength: 1.5),
            warpOp(.ripple, strength: 0.35, p1: 4, p2: 45, axis: SIMD3(1, 0, 1)),
            warpOp(.scale, strength: -2)
        ], iterations: 4, mode: .mandelboxRecurrence)
        steps[1].isEnabled = false
        let id = try #require(steps[0].groupID)
        return try #require(SavedTransformGroup(groupID: id, firstID: steps[0].id, in: steps))
    }

    @Test("The library persists full steps and protects distinct names and deleted entries")
    func persistence() throws {
        let suite = "TransformGroupTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let library = TransformGroupLibrary(defaults: defaults)
        let group = try sample()
        let another = try sample()
        #expect(!library.save(group, named: "  \n"))
        #expect(library.save(group, named: "  Spiral  "))
        #expect(!library.save(another, named: "SPIRAL"))
        #expect(library.save(another, named: "Second"))

        let reopened = TransformGroupLibrary(defaults: defaults)
        let saved = try #require(reopened.groups.last)
        #expect(saved.name == "Spiral")
        #expect(saved.id == group.id)
        #expect(saved.steps == group.steps)
        #expect(!reopened.rename(group.id, to: "Second"))
        #expect(reopened.rename(group.id, to: "Loop"))
        let copy = saved.makeCopy()
        #expect(TransformGroupLibrary(defaults: defaults).groups.last?.name == "Loop")
        #expect(reopened.delete(group.id))
        #expect(!reopened.rename(group.id, to: "Stale edit"))
        #expect(TransformGroupLibrary(defaults: defaults).groups.map(\.name) == ["Second"])
        #expect(copy.allSatisfy { $0.groupName == "Spiral" })
    }

    @Test("A saved group keeps its bypass and independent child switches when inserted")
    func bypassedCopy() throws {
        var steps = try sample().steps
        for index in steps.indices { steps[index].groupEnabled = false }
        let id = try #require(steps[0].groupID)
        let group = try #require(SavedTransformGroup(groupID: id, firstID: steps[0].id, in: steps))
        let copy = try JSONDecoder().decode(SavedTransformGroup.self, from: JSONEncoder().encode(group)).makeCopy()
        #expect(copy.first?.groupID != id)
        #expect(copy.allSatisfy { !$0.effectiveGroupEnabled })
        #expect(copy.map(\.isEnabled) == [true, false, true])
        #expect(SpaceWarpStackSimplifier.stepsPerSample(copy) == 0)
    }

    @Test("Capture the clicked run, including edits after the card rendered")
    func captureLiveSteps() throws {
        let group = try sample()
        let id = try #require(group.steps.first?.groupID)
        let settings = RenderSettings()
        try settings.withPersistenceSuppressed {
            let first = group.steps[0].id
            settings.spaceWarpStack = [warpOp(.mirror)] + group.steps + [warpOp(.twist)]
            let cache = ControlStateStore(renderSettings: settings)
            #expect(cache.updateSpaceWarpOp(id: first) { $0.strength = 0.75 })
            let live = settings.spaceWarpStack
            let captured = try #require(SavedTransformGroup(groupID: id, firstID: first, in: live))
            #expect(captured.steps == Array(live[1...3]))
            #expect(captured.steps.first?.strength == 0.75)
            #expect(SavedTransformGroup(groupID: id, firstID: live[2].id, in: live) == nil)
            #expect(SavedTransformGroup(groupID: UUID(), firstID: first, in: live) == nil)
            #expect(SavedTransformGroup(groupID: id, firstID: first, in: []) == nil)
            var unknown = live
            unknown[2].type = Int32.max
            #expect(SavedTransformGroup(groupID: id, firstID: first, in: unknown) == nil)
        }
    }

    @Test("Adding twice creates separate editable groups that round-trip in a scene preset")
    func independentInstances() throws {
        let group = try sample()
        let settings = RenderSettings()
        try settings.withPersistenceSuppressed {
            settings.spaceWarpStack = [warpOp(.mirror)]
            let cache = ControlStateStore(renderSettings: settings)
            // Simulate a scene replacement before the editor's next cache refresh.
            let existing = warpOp(.twist)
            settings.spaceWarpStack = [existing]
            let mapping = MusicReactiveMapping(target: .spaceWarp0, source: .bass, amount: 1, isEnabled: true)
            settings.musicReactiveMappings = [mapping]
            let first = try #require(cache.appendTransformGroup(group, allows: { _ in true }))
            let second = try #require(cache.appendTransformGroup(group, allows: { _ in true }))
            let live = settings.spaceWarpStack
            #expect(live.count == 7)
            #expect(live == cache.spaceWarpStack)
            #expect(live.first == existing)
            #expect(settings.musicReactiveMappings == [mapping])
            #expect(first != second)
            #expect(first != group.steps.first?.groupID)
            #expect(Set((group.steps + live).map(\.id)).count == 10)
            for id in [first, second] {
                let steps = live.filter { $0.groupID == id }
                #expect(steps.map(\.kind) == [.boxFold, .ripple, .scale])
                #expect(steps.map(\.isEnabled) == [true, false, true])
                #expect(steps.map(\.p2) == group.steps.map(\.p2))
                #expect(steps.allSatisfy { $0.groupName == group.name &&
                    $0.groupIterations == 4 && $0.groupMode == .mandelboxRecurrence })
            }
            #expect(cache.updateSpaceWarpOp(id: live[1].id) { $0.strength = 0.25 })
            #expect(settings.spaceWarpStack[4].strength == 1.5)
            #expect(group.steps[0].strength == 1.5)
        }
        let preset = FractalPreset.fromSettings(settings, name: "Groups")
        let decoded = try JSONDecoder().decode(FractalPreset.self, from: JSONEncoder().encode(preset))
        #expect(decoded.spaceWarpOps == settings.spaceWarpStack)
        #expect(decoded.sceneState?.space.warpStack == settings.spaceWarpStack)
    }

    @Test("Every transform packs the same Metal operands and repeat controls after saving and copying")
    func packedCopies() throws {
        let kinds = SpaceWarpKind.allCases
        let cap = Int(kMaxSpaceWarpOps)
        for start in stride(from: 0, to: kinds.count, by: cap) {
            let ops = kinds[start...].prefix(cap).map { warpOp($0) }
            let steps = warpGroup(ops, iterations: 3, mode: .mandelboxRecurrence)
            let id = try #require(steps[0].groupID)
            let entry = try #require(SavedTransformGroup(groupID: id, firstID: steps[0].id, in: steps))
            let saved = try JSONEncoder().encode(entry)
            let restored = try JSONDecoder().decode(SavedTransformGroup.self, from: saved)
            let original = cSpaceWarpStack(from: steps)
            let copy = cSpaceWarpStack(from: restored.makeCopy())
            #expect(original.count > 0)
            #expect(original.count == copy.count)
            let byteCount = Int(original.count) * MemoryLayout<SpaceWarpOp>.stride
            let before = withUnsafeBytes(of: original.ops) { Data($0.prefix(byteCount)) }
            let after = withUnsafeBytes(of: copy.ops) { Data($0.prefix(byteCount)) }
            #expect(before == after)
        }
    }

    @Test("Check the current stack cap and access for the entire group before adding anything")
    func atomicAppend() throws {
        let group = try sample()
        let settings = RenderSettings()
        settings.withPersistenceSuppressed {
            settings.spaceWarpStack = []
            let cache = ControlStateStore(renderSettings: settings)
            let cap = Int(kMaxSpaceWarpOps)
            let full = (0..<(cap - group.steps.count + 1)).map { _ in warpOp(.twist) }
            settings.spaceWarpStack = full
            let initial = cache.spaceWarpStructureRevision
            #expect(cache.appendTransformGroup(group, allows: { _ in true }) == nil)
            #expect(settings.spaceWarpStack == full)
            settings.spaceWarpStack = Array(full.dropLast())
            #expect(cache.appendTransformGroup(group, allows: { $0.kind != .ripple }) == nil)
            #expect(settings.spaceWarpStack == Array(full.dropLast()))
            #expect(cache.spaceWarpStructureRevision == initial)
            #expect(cache.appendTransformGroup(group, allows: { _ in true }) != nil)
            #expect(settings.spaceWarpStack.count == cap)
            #expect(cache.spaceWarpStructureRevision == initial + 1)
        }
    }

    @Test("Unreadable saved data survives an attempted save")
    func protectsUnreadableLibrary() throws {
        let suite = "TransformGroupTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let bytes = Data([0xff, 0x11])
        defaults.set(bytes, forKey: "savedTransformGroups")
        let library = TransformGroupLibrary(defaults: defaults)
        let group = try sample()
        #expect(library.loadFailed)
        #expect(!library.save(group, named: "New"))
        #expect(defaults.data(forKey: "savedTransformGroups") == bytes)
    }
}
