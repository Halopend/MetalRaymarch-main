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
    /// PresetManager bundle scan (Scenes + Mixed), plus
    /// "Music Presets", where the shipped music-reactive examples live.
    private static let sceneDirs = ["Scenes", "Mixed", "Music Presets"]

    private static func files(withExtension ext: String, in subdir: String) -> [URL] {
        let dir = examplesDir.appendingPathComponent(subdir)
        let urls = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        // A scene is a `.thresh` (references only) or a `.threshx` (carries
        // its own formula and effects): asking for one asks for both.
        let wanted: Set<String> = ext == "thresh" ? ["thresh", "threshx"] : [ext]
        return urls
            .filter { wanted.contains($0.pathExtension.lowercased()) }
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

    @MainActor
    @Test("Menger Sponge loads as the built-in Menger formula with no transforms")
    func mengerSpongeIsNative() throws {
        let url = Self.examplesDir.appendingPathComponent("Scenes/Menger_Sponge_74E75FBE.thresh")
        let preset = try SceneFileCodec.decode(FractalPreset.self, from: Data(contentsOf: url), decoder: Self.iso8601Decoder())
        let settings = RenderSettings()
        settings.withPersistenceSuppressed { preset.apply(to: settings) }
        // The built-in formula is several times faster than a Sphere with a
        // fold group (Benchmarks/TransformPairs), so the scene uses it.
        #expect(preset.embeddedFormula == nil)
        #expect(settings.fractalType == .menger)
        #expect(settings.fractalIterations == 6)
        #expect(settings.spaceWarpStack.isEmpty)
        let params = settings.formulaParams.params
        #expect(params.0 == 3 && params.1 == 1 && params.2 == 1 && params.3 == 1)
    }

    private func clowningAround() throws -> FractalPreset {
        let url = Self.examplesDir.appendingPathComponent("Scenes/Clowning_Around_066CA100.threshx")
        return try SceneFileCodec.decode(FractalPreset.self, from: Data(contentsOf: url), decoder: Self.iso8601Decoder())
    }

    @Test("No two bundled scenes share an ID; the app would keep only one")
    func bundledSceneIDsAreUnique() throws {
        let files = FileManager.default.enumerator(at: Self.examplesDir, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { ["thresh", "threshx"].contains($0.pathExtension) } ?? []
        #expect(files.count > 50)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var owners: [UUID: String] = [:]
        for file in files {
            let id = try SceneFileCodec.decode(FractalPreset.self, from: Data(contentsOf: file), decoder: decoder).id
            #expect(owners[id] == nil, "\(file.lastPathComponent) shares its ID with \(owners[id] ?? "")")
            owners[id] = file.lastPathComponent
        }
    }

    @Test("CLOWNING AROUND is marked for Vision Pro")
    func clowningAroundIsMarkedForVisionPro() throws {
        let preset = try clowningAround()
        #expect(
            preset.platformVisibility == .all,
            "CLOWNING AROUND must stay available on Vision Pro"
        )
        #expect(
            !preset.tags.contains(where: SceneTagging.isReserved),
            "the legacy visibility tag must not ride along as a user tag"
        )
    }

    @Test("Clowning Around owns its transforms and keeps the original music slots")
    func clowningAroundDE() throws {
        let preset = try clowningAround()
        let de = try #require(preset.embeddedFormula)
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
        #expect(preset.sceneState?.audioReactive == audio)
        let source = try CustomShaderCompiler.synthesizeSource(fractal: de, spaceWarp: nil)
        #expect(source.contains("float DE_Kleinian_Dist("))
        // The look depends on this formula letting rays through the kaleidoscope's cuts. Do not correct it.
        #expect(de.sourceHash == "7bc69761fb53457c0a515869fc02e2abc881524493ba0f5f24c77a68c50967f4")
    }

    @Test("Only an untouched Clowning Around seed adopts the embedded formula")
    func clowningAroundSeed() throws {
        let bundled = try clowningAround()
        var old = bundled
        old.updatedAt = old.createdAt
        old.embeddedFormula = nil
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
        let updated = try #require(PresetManager.upgradingClowningAround(old, from: bundled))
        #expect(updated.embeddedFormula == bundled.embeddedFormula)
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

    @Test("A saved Clowning Around with the joined formula takes the original back and keeps its values")
    func clowningAroundFormulaRestored() throws {
        let bundled = try clowningAround()
        var saved = bundled
        saved.updatedAt = saved.createdAt.addingTimeInterval(100)
        saved.formulaParamValues?[0] = -0.5
        saved.embeddedFormula?.metalSource = try String(contentsOf: Self.examplesDir.appendingPathComponent("../../ThresholdTests/Fixtures/ClowningAroundJoined.metal.txt"), encoding: .utf8)
        #expect(saved.embeddedFormula?.sourceHash == PresetManager.joinedClowningAroundHash)
        let updated = try #require(PresetManager.upgradingClowningAround(saved, from: bundled))
        #expect(updated.embeddedFormula?.metalSource == bundled.embeddedFormula?.metalSource)
        #expect(updated.formulaParamValues == saved.formulaParamValues)
        #expect(PresetManager.upgradingClowningAround(updated, from: bundled) == nil)
        saved.embeddedFormula?.metalSource += "// mine"
        #expect(PresetManager.upgradingClowningAround(saved, from: bundled) == nil)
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
