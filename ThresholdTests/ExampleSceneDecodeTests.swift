//
//  ExampleSceneDecodeTests.swift
//  ThresholdTests
//
//  End-to-end guard for the EXTERNAL scene-loading pipeline: every shipped
//  example file (.thresh / .threshanim / .threshfx) must
//  decode through the SAME decoders the app uses when a user opens one of these
//  files from Finder / Files / drag-drop (AppModel.openExternalFile ->
//  PresetManager.decodePreset / AnimationManager.decodeScene /
//  EmbeddedFormulaContainer.decode).
//
//  Why this exists: the production decoders use `.iso8601` date strategy and the
//  example files store dates as ISO8601 strings; `createdAt` is a *required*
//  field on FractalPreset. A decoder-strategy drift, a renamed/removed required
//  key, or a malformed example file would silently break "open scene from
//  Finder" with no compile-time signal. This test reproduces the exact decode
//  the app performs, over the real shipped assets, headlessly.
//

import Testing
import Foundation
@testable import Threshold

@Suite("External scene loading — every example file decodes through the production path")
struct ExampleSceneDecodeTests {

    /// Repo `Threshold/Examples` directory, located relative to this test's
    /// source file so the test is independent of bundle-resource packaging.
    private static var examplesDir: URL {
        // .../ThresholdTests/ExampleSceneDecodeTests.swift -> repo root -> Threshold/Examples
        let thisFile = URL(fileURLWithPath: #filePath)
        let repoRoot = thisFile.deletingLastPathComponent().deletingLastPathComponent()
        return repoRoot.appendingPathComponent("Threshold/Examples")
    }

    /// Every Examples subfolder that ships scene/music presets. Mirrors the
    /// PresetManager bundle scan (Scenes + Mixed + Custom Scene Example), plus
    /// "Music Presets", where the shipped music-reactive examples live.
    private static let sceneDirs = ["Scenes", "Mixed", "Custom Scene Example", "Music Presets"]

    private static func files(withExtension ext: String, in subdir: String) -> [URL] {
        let dir = examplesDir.appendingPathComponent(subdir)
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil
        )) ?? []
        return urls
            .filter { $0.pathExtension.lowercased() == ext }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func files(withExtension ext: String, inAny subdirs: [String]) -> [URL] {
        subdirs.flatMap { files(withExtension: ext, in: $0) }
    }

    // Mirrors PresetManager.presetDecoder / AnimationManager.sceneDecoder.
    private static func iso8601Decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    @Test("Examples directory is present and non-empty")
    func examplesDirectoryExists() {
        let scenes = Self.files(withExtension: "thresh", inAny: Self.sceneDirs)
        let music = Self.files(withExtension: "thresh", in: "Music Presets")
        let anims = Self.files(withExtension: "threshanim", in: "Animations")
        let fx = Self.files(withExtension: "threshfx", in: "Formulas")
        #expect(!scenes.isEmpty, "no .thresh example files found at \(Self.examplesDir.path)")
        #expect(!music.isEmpty, "no music preset example files found")
        #expect(!anims.isEmpty, "no .threshanim example files found")
        #expect(!fx.isEmpty, "no .threshfx example files found")
    }

    @Test("Every bundled scene decodes as a FractalPreset (the .onOpenURL preset path)")
    func scenesDecode() throws {
        let decoder = Self.iso8601Decoder()
        let files = Self.files(withExtension: "thresh", inAny: Self.sceneDirs)
        for url in files {
            let data = try Data(contentsOf: url)
            #expect(throws: Never.self, "FAILED to decode \(url.lastPathComponent)") {
                _ = try SceneFileCodec.decode(FractalPreset.self, from: data, decoder: decoder)
            }
        }
    }

    /// Music Presets that ship on every platform. Tuned, Tunnel and Klienian were
    /// plain `.thresh` files before the examples moved off `.threshmp`, so this
    /// check never covered them; they are listed to keep their current
    /// classification.
    private static let unrestrictedMusicPresets: Set<String> = [
        "CLOWNING_AROUND.thresh", "Tuned.thresh", "Tunnel.thresh", "Klienian_3EB56755.thresh",
    ]

    @Test("Every bundled music preset except the unrestricted ones is explicitly Mac-only")
    func bundledMusicPresetsAreMacOnly() throws {
        let decoder = Self.iso8601Decoder()
        let files = Self.files(withExtension: "thresh", in: "Music Presets")
            .filter { !Self.unrestrictedMusicPresets.contains($0.lastPathComponent) }
        for url in files {
            let preset = try SceneFileCodec.decode(FractalPreset.self, from: Data(contentsOf: url), decoder: decoder)
            #expect(
                PlatformVisibility.resolved(preset.platformVisibility) == .mac,
                "\(url.lastPathComponent) must be classified Mac-only"
            )
        }
    }

    @MainActor
    @Test("Menger Sponge loads as a Sphere with an editable six-pass fold")
    func mengerSpongeFromSphere() throws {
        let url = Self.examplesDir.appendingPathComponent("Scenes/Menger Sponge.thresh")
        let preset = try SceneFileCodec.decode(FractalPreset.self, from: Data(contentsOf: url), decoder: Self.iso8601Decoder())
        let settings = RenderSettings()
        settings.withPersistenceSuppressed { preset.apply(to: settings) }
        #expect(preset.embeddedFormula?.bundledConstructionPrimitiveKind == .sphere)
        #expect(settings.fractalType == .constructionPrimitive)
        #expect(settings.formulaParams.params.0 == Float(FractalPrimitiveKind.sphere.selector))

        let stack = settings.spaceWarpStack
        try #require(stack.map(\.kind) == [.mengerFold, .scale, .translate, .planeFold, .scale])
        #expect(stack.allSatisfy { $0.isEnabled })
        let group = try #require(stack[0].groupID)
        #expect(stack.prefix(4).allSatisfy {
            $0.groupID == group && $0.effectiveGroupIterations == 6 && $0.effectiveGroupMode == .repeatOutput
        })
        #expect(stack.prefix(4).map(\.strength) == [1, 3, 1, 1])
        #expect(stack[2].axis == SIMD3<Float>(-2, -2, -2))
        #expect(stack[3].axis == SIMD3<Float>(0, 0, 1) && stack[3].p1 == -1)

        // Six scales give 729. Native Menger accumulates d = 3d + 1, giving 1093.
        // Feedback scales the point by 1 + s and the distance divisor by 1 + |s|.
        let correction = stack[4]
        #expect(correction.groupID != nil && correction.groupID != group)
        #expect(correction.effectiveGroupIterations == 1 && correction.effectiveGroupMode == .mandelboxRecurrence)
        let radius = settings.formulaParams.params.1
        #expect(abs(radius - (1 + correction.strength)) < 1e-6)
        #expect(abs(729 * (1 + abs(correction.strength)) / radius - 1093) < 0.001)
    }

    private func clowningAround() throws -> FractalPreset {
        let url = Self.examplesDir.appendingPathComponent("Music Presets/CLOWNING_AROUND.thresh")
        return try SceneFileCodec.decode(FractalPreset.self, from: Data(contentsOf: url), decoder: Self.iso8601Decoder())
    }

    @Test("CLOWNING AROUND carries no Mac requirement — it ships on every platform")
    func clowningAroundIsUnrestricted() throws {
        let preset = try clowningAround()
        #expect(
            PlatformVisibility.resolved(preset.platformVisibility) == .all,
            "CLOWNING AROUND must not be classified Mac-only"
        )
        #expect(
            !preset.tags.contains(where: SceneTagging.isReserved),
            "the legacy Mac-only tag must not ride along as a user tag"
        )
    }

    @Test("Clowning Around owns its transforms and keeps the original music slots")
    func clowningAroundDE() throws {
        let preset = try clowningAround()
        let de = try #require(preset.embeddedFormula)
        #expect(preset.showFormulaInFractalMenu == false)
        #expect(preset.fractalType == .custom)
        #expect(preset.maxRaySteps == 88)
        #expect(preset.sceneState?.geometry.fractalType == .custom)
        #expect(preset.spaceWarpOps?.isEmpty == true)
        #expect(preset.sceneState?.space.warpStack.isEmpty == true)
        #expect(de.shaderContract?.dependencies == [.kleinian])
        #expect(de.params.map(\.index) == Array(0..<8))
        let values = try #require(preset.formulaParamValues)
        #expect(de.params.map(\.default) == Array(values.prefix(8)))
        let audio = try #require(preset.audioReactiveConfig)
        #expect(audio.musicReactiveMappings.map(\.target) == [
            .fractalScale, .formulaParam0, .formulaParam1, .formulaParam2, .formulaParam3,
            .glow, .fog, .bloom, .gradientOffset
        ])
        #expect(audio.tripletMusicGains["Mins"] == nil)
        #expect(preset.sceneState?.audioReactive == audio)
        let source = try CustomShaderCompiler.synthesizeSource(fractal: de, spaceWarp: nil)
        #expect(source.contains("float DE_Kleinian_Dist("))
    }

    @Test("Only an untouched Clowning Around seed adopts the embedded formula")
    func clowningAroundSeed() throws {
        let bundled = try clowningAround()
        var old = bundled
        old.updatedAt = old.createdAt
        old.embeddedFormula = nil
        old.showFormulaInFractalMenu = nil
        old.fractalType = .kleinian
        old.sceneState?.geometry.fractalType = .kleinian
        old.maxRaySteps = 68
        old.sceneState?.quality.baseMaxRaySteps = 68
        let stack = [
            warpOp(.scaleRepeat, strength: 0.15138534, p1: 2.0659227),
            warpOp(.kaleidoscope, strength: 2, p1: 7.9882812),
            warpOp(.boxFold, strength: 1, p1: 1.938062),
            warpOp(.inversion, strength: 0.80227697, p1: 2.2428055)
        ]
        old.spaceWarpOps = stack
        old.sceneState?.space.warpStack = stack
        old.audioReactiveConfig?.tripletMusicGains["Mins"] = 2
        old.sceneState?.audioReactive.tripletMusicGains["Mins"] = 2
        let updated = try #require(PresetManager.upgradingClowningAround(old, from: bundled))
        #expect(updated.embeddedFormula == bundled.embeddedFormula)
        #expect(updated.showFormulaInFractalMenu == false)
        #expect(updated.spaceWarpOps?.isEmpty == true)
        #expect(updated.sceneState == bundled.sceneState)
        #expect(updated.audioReactiveConfig == bundled.audioReactiveConfig)
        #expect(PresetManager.upgradingClowningAround(updated, from: bundled) == nil)
        var tweaked = old
        tweaked.spaceWarpOps?[1].p1 = 6
        tweaked.sceneState?.space.warpStack[1].p1 = 6
        #expect(PresetManager.upgradingClowningAround(tweaked, from: bundled) == nil)
        old.updatedAt = old.createdAt.addingTimeInterval(1)
        #expect(PresetManager.upgradingClowningAround(old, from: bundled) == nil)
    }

    @Test("Every .threshanim decodes as an AnimationScene (animation import path)")
    func threshanimsDecode() throws {
        let decoder = Self.iso8601Decoder()
        let files = Self.files(withExtension: "threshanim", in: "Animations")
        for url in files {
            let data = try Data(contentsOf: url)
            #expect(throws: Never.self, "FAILED to decode \(url.lastPathComponent)") {
                _ = try SceneFileCodec.decode(AnimationScene.self, from: data, decoder: decoder)
            }
        }
    }

    @Test("Every .threshfx decodes + validates as an EmbeddedFormulaContainer (custom-formula path)")
    func threshfxDecode() throws {
        let files = Self.files(withExtension: "threshfx", inAny: ["Formulas", "Scenes"])
        for url in files {
            #expect(throws: Never.self, "FAILED to decode/validate \(url.lastPathComponent)") {
                _ = try EmbeddedFormulaContainer.decode(fromContainerAt: url)
            }
        }
    }

    @Test("Mixed-immersion classification travels in the file, not the folder")
    func mixedClassificationIsInFile() throws {
        // The bundled loader no longer sniffs the `Examples/Mixed` folder name
        // (and the bundle flattens it anyway), so every Mixed example must
        // classify itself through `mixedModeScene`.
        let decoder = Self.iso8601Decoder()
        let files = Self.files(withExtension: "thresh", in: "Mixed")
        #expect(!files.isEmpty, "expected shipped Mixed examples")
        for url in files {
            let preset = try SceneFileCodec.decode(FractalPreset.self, from: Data(contentsOf: url), decoder: decoder)
            #expect(
                preset.mixedModeScene == true,
                "\(url.lastPathComponent) must carry mixedModeScene:true in the file"
            )
        }
    }
}
