import Foundation
import Testing
@testable import Threshold

@Suite("Transformation equation unlock")
struct TransformationEquationUnlockTests {
    @Test("Catalog covers every built-in kind exactly once")
    func completeUniqueCoverage() {
        let lessons = TransformationEquationCatalog.lessons
        let lessonIDs = lessons.map(\.id)
        let kindIDs = SpaceWarpKind.allCases.map(\.rawValue)

        #expect(lessons.count == 31)
        #expect(lessons.count == SpaceWarpKind.allCases.count)
        #expect(Set(lessonIDs) == Set(SpaceWarpKind.allCases.map(TransformationLessonID.core)))
        #expect(Set(lessonIDs).count == lessons.count)
        #expect(lessonIDs.allSatisfy { $0.rawValue.hasPrefix("core.") })
        #expect(
            TransformationUnlockProgress.runtimeKindIDs(from: Set(lessonIDs))
                == Set(kindIDs)
        )

    }

    @Test("Education levels cover the catalog once in authored order")
    func educationLevelCoverage() {
        let levels = TransformationEducationPath.levels
        let orderedKinds = levels.flatMap(\.kinds)

        #expect(levels.map(\.id) == [1, 2, 3, 4, 5])
        #expect(levels.map(\.requiredToAdvance) == [2, 3, 4, 2, nil])
        #expect(levels.map(\.kinds) == [
            [.scale, .mirror, .tiling, .translate],
            [.ripple, .boxFold, .planeFold, .offsetFold],
            [.sphereFold, .inversion, .shells, .compressionShells,
             .kaleidoscope, .circle, .scaleRepeat, .spiralRepeat, .pinchBulge,
             .ringWrap, .mobius],
            [.mengerFold, .twist, .bend, .rotate, .vortex, .helicalRepeat, .rotate4D],
            [.coxeter, .icosahedralCut, .mandelboxStep, .juliaStep, .mandelbulbStep],
        ])
        #expect(orderedKinds.count == SpaceWarpKind.allCases.count)
        #expect(Set(orderedKinds) == Set(SpaceWarpKind.allCases))
        #expect(Set(orderedKinds).count == orderedKinds.count)
        #expect(levels.allSatisfy { $0.lessons.map(\.kind) == $0.kinds })
        for level in levels {
            for kind in level.kinds {
                #expect(TransformationEducationPath.level(containing: kind)?.id == level.id)
            }
        }
    }

    @Test("Unlock progress round-trips stable semantic lesson IDs")
    func progressRoundTrip() {
        let expected: Set<TransformationLessonID> = [
            .core(.mirror),
            .core(.scale),
            .core(.tiling),
        ]
        let encoded = TransformationUnlockProgress.encode(expected)

        #expect(TransformationUnlockProgress.defaultsKey == "Transformations.unlockedEquationLessonIDs.v2")
        #expect(encoded == #"["core.mirror","core.scale","core.tiling"]"#)
        #expect(TransformationUnlockProgress.decode(encoded) == expected)
        #expect(TransformationUnlockProgress.runtimeKindIDs(from: expected) == [
            SpaceWarpKind.mirror.rawValue,
            SpaceWarpKind.scale.rawValue,
            SpaceWarpKind.tiling.rawValue,
        ])
    }

    @Test("Education levels open at their authored boundaries")
    func educationProgressionBoundaries() {
        func ids(_ kinds: [SpaceWarpKind]) -> Set<TransformationLessonID> {
            Set(kinds.map(TransformationLessonID.core))
        }

        let empty: Set<TransformationLessonID> = []
        #expect(TransformationEducationPath.unlockedLevelIDs(mappedIDs: empty) == [1])
        #expect(TransformationEducationPath.guideLessons(mappedIDs: empty).map(\.kind) == [
            .scale, .mirror, .tiling, .translate,
        ])

        let oneFoundation = ids([.mirror])
        #expect(TransformationEducationPath.unlockedLevelIDs(mappedIDs: oneFoundation) == [1])

        let openLevelTwo = ids([.mirror, .scale])
        #expect(TransformationEducationPath.unlockedLevelIDs(mappedIDs: openLevelTwo) == [1, 2])

        let twoFolds = openLevelTwo.union(ids([.ripple, .boxFold]))
        #expect(TransformationEducationPath.unlockedLevelIDs(mappedIDs: twoFolds) == [1, 2])

        let openLevelThree = twoFolds.union(ids([.planeFold]))
        #expect(TransformationEducationPath.unlockedLevelIDs(mappedIDs: openLevelThree) == [1, 2, 3])

        let threeRadial = openLevelThree.union(ids([.sphereFold, .inversion, .shells]))
        #expect(TransformationEducationPath.unlockedLevelIDs(mappedIDs: threeRadial) == [1, 2, 3])

        let openLevelFour = threeRadial.union(ids([.kaleidoscope]))
        #expect(TransformationEducationPath.unlockedLevelIDs(mappedIDs: openLevelFour) == [1, 2, 3, 4])

        let oneComposition = openLevelFour.union(ids([.mengerFold]))
        #expect(TransformationEducationPath.unlockedLevelIDs(mappedIDs: oneComposition) == [1, 2, 3, 4])

        let openLevelFive = oneComposition.union(ids([.twist]))
        #expect(TransformationEducationPath.unlockedLevelIDs(mappedIDs: openLevelFive) == [1, 2, 3, 4, 5])
        #expect(TransformationEducationPath.deepestUnlockedLevel(mappedIDs: openLevelFive).id == 5)

        let everything = ids(SpaceWarpKind.allCases)
        #expect(TransformationEducationPath.unlockedLevelIDs(mappedIDs: everything) == [1, 2, 3, 4, 5])
        #expect(TransformationEducationPath.levels.allSatisfy {
            TransformationEducationPath.isComplete($0, mappedIDs: everything)
        })
        #expect(TransformationEducationPath.guideLessons(mappedIDs: everything).count == 31)
    }

    @Test("Out-of-order knowledge stays mapped without skipping level gates")
    func outOfOrderEducationProgress() {
        let outOfOrder: Set<TransformationLessonID> = [
            .core(.ripple),
            .core(.boxFold),
            .core(.planeFold),
            .core(.coxeter),
        ]

        #expect(TransformationEducationPath.unlockedLevelIDs(mappedIDs: outOfOrder) == [1])
        let guideKinds = TransformationEducationPath.guideLessons(mappedIDs: outOfOrder).map(\.kind)
        #expect(guideKinds == [
            .scale, .mirror, .tiling, .translate,
            .ripple, .boxFold, .planeFold,
            .coxeter,
        ])
    }

    @Test("Education guidance follows the deepest open level")
    func educationGuidance() {
        func ids(_ kinds: [SpaceWarpKind]) -> Set<TransformationLessonID> {
            Set(kinds.map(TransformationLessonID.core))
        }

        let empty: Set<TransformationLessonID> = []
        #expect(TransformationEducationPath.preferredLesson(mappedIDs: empty)?.kind == .scale)

        let oneFoundation = ids([.scale])
        #expect(TransformationEducationPath.preferredLesson(mappedIDs: oneFoundation)?.kind == .mirror)

        let openLevelTwo = ids([.mirror, .scale])
        #expect(TransformationEducationPath.preferredLesson(mappedIDs: openLevelTwo)?.kind == .ripple)
    }

    @Test("One threshold mapping opens every level it reaches")
    func cascadingLevelUnlock() {
        let before: Set<TransformationLessonID> = [
            .core(.mirror),
            .core(.ripple),
            .core(.boxFold),
            .core(.planeFold),
            .core(.sphereFold),
            .core(.inversion),
            .core(.shells),
            .core(.kaleidoscope),
            .core(.mengerFold),
            .core(.twist),
        ]
        var after = before
        after.insert(.core(.scale))

        #expect(TransformationEducationPath.unlockedLevelIDs(mappedIDs: before) == [1])
        #expect(TransformationEducationPath.unlockedLevelIDs(mappedIDs: after) == [1, 2, 3, 4, 5])
        #expect(TransformationEducationPath.preferredLesson(mappedIDs: after)?.kind == .coxeter)

        let finalLevelComplete = after.union([
            .core(.coxeter),
            .core(.icosahedralCut),
            .core(.mandelboxStep),
            .core(.juliaStep),
            .core(.mandelbulbStep),
        ])
        #expect(TransformationEducationPath.isComplete(
            TransformationEducationPath.levels[4],
            mappedIDs: finalLevelComplete
        ))
    }

    @Test("Edit opens the catalog without granting Learn progress")
    func experienceModeAccess() {
        let encoded = TransformationUnlockProgress.unlock(.mirror, in: "")
        let mappedLessons = TransformationUnlockProgress.decode(encoded)
        let mapped = TransformationUnlockProgress.runtimeKindIDs(from: mappedLessons)

        #expect(TransformationExperienceMode.defaultsKey == "Transformations.experienceMode.v1")
        #expect(TransformationExperienceMode.decode("education") == .education)
        #expect(TransformationExperienceMode.decode("justUse") == .justUse)
        #expect(TransformationExperienceMode.decode("unexpected") == .justUse)

        #expect(TransformationAccessPolicy.addMenuLessons(
            mode: .education,
            mappedIDs: mapped
        ).map(\.kind) == [.mirror])
        #expect(TransformationAccessPolicy.canAdd(
            .mirror,
            mode: .education,
            mappedIDs: mapped
        ))
        #expect(!TransformationAccessPolicy.canAdd(
            .twist,
            mode: .education,
            mappedIDs: mapped
        ))
        #expect(TransformationAccessPolicy.canAdd(
            .twist,
            mode: .justUse,
            mappedIDs: mapped
        ))
        #expect(TransformationAccessPolicy.addMenuLessons(
            mode: .justUse,
            mappedIDs: mapped
        ).map(\.kind) == TransformationEquationCatalog.lessons.map(\.kind))
        #expect(!TransformationAccessPolicy.canInteract(
            withRawKindID: 999,
            mode: .justUse,
            mappedIDs: [SpaceWarpKind.twist.rawValue]
        ))
        #expect(TransformationUnlockProgress.encode(mappedLessons) == encoded)
    }

    @Test("Education blocks hidden music modulation at the render boundary")
    func runtimeMusicAccessBoundary() {
        func packedStrength(_ settings: RenderSettings) -> Float {
            withUnsafePointer(to: settings.snapshot().spaceWarpStack.ops) { tuple in
                tuple.withMemoryRebound(
                    to: SpaceWarpOp.self,
                    capacity: Int(kMaxSpaceWarpOps)
                ) { $0[0].strength }
            }
        }

        let settings = RenderSettings()
        var op = SpaceWarpOpValue(kind: .twist)
        op.strength = 0.4
        settings.spaceWarpStack = [op]
        let offset = [
            SpaceWarpFieldKey(slot: 0, field: .strength): Float(0.5),
        ]

        // RenderSettings stays permissive for standalone lower-level callers;
        // AppModel installs the persisted app policy before rendering begins.
        settings.setSpaceWarpAudioOffsets(offset)
        #expect(abs(packedStrength(settings) - 0.9) < 1e-5)
        settings.setSpaceWarpAudioOffsets([:])

        settings.setSpaceWarpInteractionAccess(
            allowsUnmapped: false,
            mappedKindIDs: []
        )
        settings.setSpaceWarpAudioOffsets(offset)
        #expect(abs(packedStrength(settings) - 0.4) < 1e-5)

        settings.setSpaceWarpInteractionAccess(
            allowsUnmapped: false,
            mappedKindIDs: [SpaceWarpKind.twist.rawValue]
        )
        settings.setSpaceWarpAudioOffsets(offset)
        #expect(abs(packedStrength(settings) - 0.9) < 1e-5)

        // Relocking removes an already-published transient immediately.
        settings.setSpaceWarpInteractionAccess(
            allowsUnmapped: false,
            mappedKindIDs: []
        )
        #expect(abs(packedStrength(settings) - 0.4) < 1e-5)

        // A future raw kind must not inherit Twist's access through the model's
        // rendering fallback. It never reaches the packed stack at all.
        var unknown = op
        unknown.type = 999
        settings.spaceWarpStack = [unknown]
        settings.setSpaceWarpInteractionAccess(
            allowsUnmapped: false,
            mappedKindIDs: [SpaceWarpKind.twist.rawValue]
        )
        settings.setSpaceWarpAudioOffsets(offset)
        #expect(packedStrength(settings) == 0)

        settings.setSpaceWarpInteractionAccess(
            allowsUnmapped: true,
            mappedKindIDs: []
        )
        settings.setSpaceWarpAudioOffsets(offset)
        #expect(packedStrength(settings) == 0)

        settings.spaceWarpStack = [op]
        settings.setSpaceWarpInteractionAccess(
            allowsUnmapped: true,
            mappedKindIDs: []
        )
        settings.setSpaceWarpAudioOffsets(offset)
        #expect(abs(packedStrength(settings) - 0.9) < 1e-5)
    }

    @Test("Unknown V2 pack IDs survive an unlock")
    func unknownPackIDPreservation() {
        let encoded = #"["future.wave","core.mirror","core.mirror","bad id"]"#

        #expect(TransformationUnlockProgress.decode(encoded) == [.core(.mirror)])
        #expect(TransformationUnlockProgress.unlock(
            .tiling,
            in: encoded
        ) == #"["core.mirror","core.tiling","future.wave"]"#)
        #expect(TransformationUnlockProgress.encode([
            TransformationLessonID(rawValue: "future.wave"),
            TransformationLessonID(rawValue: "bad id"),
            .core(.mirror),
        ]) == #"["core.mirror","future.wave"]"#)
    }

    @Test("Unlocking is idempotent")
    func progressUnlockIsIdempotent() {
        let once = TransformationUnlockProgress.unlock(.mirror, in: "")
        let twice = TransformationUnlockProgress.unlock(.mirror, in: once)
        let withScale = TransformationUnlockProgress.unlock(.scale, in: twice)

        #expect(once == twice)
        #expect(TransformationUnlockProgress.contains(.mirror, in: withScale))
        #expect(TransformationUnlockProgress.contains(.scale, in: withScale))
        #expect(!TransformationUnlockProgress.contains(.tiling, in: withScale))
    }

    @Test("Stale progress snapshots merge without losing mapped or future IDs")
    func progressSnapshotMerge() {
        let cached = #"["core.mirror","future.wave"]"#
        let freshlyPersisted = #"["core.scale","pack.echo"]"#
        let merged = TransformationUnlockProgress.unlock(
            .tiling,
            merging: [cached, freshlyPersisted]
        )

        #expect(merged == #"["core.mirror","core.scale","core.tiling","future.wave","pack.echo"]"#)
        #expect(TransformationUnlockProgress.decode(merged) == [
            .core(.mirror),
            .core(.tiling),
            .core(.scale),
        ])
    }

    @Test("Metal source scanner supports warp functions with extra arguments")
    func sourceScannerHandlesMandelboxArity() {
        let step = WarpSource.metalFunction(named: "warpMandelboxStep")
        let deUpdate = WarpSource.metalFunction(named: "warpMandelboxDEUpdate")

        #expect(step?.contains("float3 p, float3 p0, SpaceWarpOp op") == true)
        #expect(step?.contains("return fma(folded") == true)
        #expect(deUpdate?.contains("float currentDE, float originDE") == true)
        #expect(deUpdate?.contains("return fma(currentDE") == true)
    }
}
