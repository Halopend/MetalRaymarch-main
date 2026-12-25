import Foundation
import Testing
@testable import Threshold

@Suite("Under the hood: what the interface reports about the renderer")
struct UnderTheHoodTests {

    @Test("A step with no effect is reported as skipped, and is the one the packed stack drops")
    func skippedMatchesSimplifier() {
        let idle = warpOp(.rotate, strength: 0)
        let active = warpOp(.rotate, strength: 30)
        #expect(SpaceWarpStackSimplifier.isSkipped(idle))
        #expect(!SpaceWarpStackSimplifier.isSkipped(active))
        #expect(SpaceWarpStackSimplifier.simplify([idle, active]).map(\.id) == [active.id])
    }

    @Test("An identity child of a +p₀ recurrence still runs")
    func recurrenceChildIsNotSkipped() {
        var child = warpOp(.scale, strength: 1)
        #expect(SpaceWarpStackSimplifier.isSkipped(child))
        child.groupID = UUID()
        child.groupMode = .mandelboxRecurrence
        #expect(!SpaceWarpStackSimplifier.isSkipped(child))
    }

    @Test("Steps per sample count enabled work only, with group passes")
    func stepsPerSample() {
        let group = UUID()
        var a = warpOp(.boxFold), b = warpOp(.sphereFold)
        a.groupID = group; b.groupID = group
        a.groupIterations = 3; b.groupIterations = 3
        var off = warpOp(.twist)
        off.isEnabled = false
        let idle = warpOp(.rotate, strength: 0)
        #expect(SpaceWarpStackSimplifier.stepsPerSample([warpOp(.twist), a, b, off, idle]) == 7)
        #expect(SpaceWarpStackSimplifier.stepsPerSample([]) == 0)
    }

    @Test("Scene contents list enabled transforms in order and fold a group into one entry")
    func sceneContents() {
        let group = UUID()
        var a = warpOp(.boxFold), b = warpOp(.sphereFold)
        a.groupID = group; b.groupID = group
        a.groupIterations = 2; b.groupIterations = 2
        var off = warpOp(.twist)
        off.isEnabled = false
        var preset = FractalPreset(name: "Example")
        preset.spaceWarpOps = [warpOp(.coxeter), off, a, b]
        let contents = SceneContentsSummary(preset)
        #expect(contents.transforms == [
            SpaceWarpKind.coxeter.displayName,
            "(\(SpaceWarpKind.boxFold.displayName) → \(SpaceWarpKind.sphereFold.displayName)) × 2",
        ])
        #expect(contents.stepsPerSample == 5)
        #expect(SceneContentsSummary(FractalPreset(name: "Plain")).transforms.isEmpty)
    }

    @Test("Scenes using a transform ignore disabled steps and repeat no name")
    func scenesUsingTransform() {
        var uses = FractalPreset(name: "Uses")
        uses.spaceWarpOps = [warpOp(.coxeter)]
        var copy = FractalPreset(name: "Uses")
        copy.spaceWarpOps = [warpOp(.coxeter)]
        var disabled = FractalPreset(name: "Disabled")
        var op = warpOp(.coxeter)
        op.isEnabled = false
        disabled.spaceWarpOps = [op]
        #expect(SceneContentsSummary.sceneNames(using: .coxeter, in: [uses, copy, disabled]) == ["Uses"])
    }

    @Test("Every entry about the Coxeter fold carries a renderer note")
    @MainActor func rendererNotes() {
        for topic in SymmetryTopic.allCases where RendererNote.usesCoxeterFold(topic) {
            #expect(RendererNote.text(topic) != nil)
        }
        #expect(RendererNote.text(.duals) == nil)
    }
}
