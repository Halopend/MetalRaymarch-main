import Foundation
import simd
import Testing
@testable import Threshold

@Suite("Switches baked by a scene's first compile")
struct FirstCompileSwitchesTests {
    private func word<T>(_ field: KeyPath<Uniforms, T>) -> Int {
        MemoryLayout<Uniforms>.offset(of: field)! / 4
    }

    @Test("Switches are baked on the first draw, and nothing a slider moves")
    func switchesOnly() throws {
        var switches = FirstCompileSwitches()
        var uniforms = Uniforms()
        uniforms.shadowsEnabled = 1
        uniforms.colorMix = 0.25
        uniforms.fractalIterations = 9
        let result = switches.observe(uniforms, drivers: ShaderParameterDrivers(), at: 0)
        let first = try #require(result)
        #expect(first.words[word(\.shadowsEnabled)] == 1)
        #expect(first.words[word(\.colorMix)] == nil)
        #expect(first.words[word(\.fractalIterations)] == nil)
        #expect(first.words[word(\.maxRaySteps)] == nil)
        let baked = first.words.indices.filter { first.words[$0] != nil }
        #expect(baked == ShaderParameterLayout.switchWords)

        // Dragging sliders asks for no other pipeline.
        for step in 1...20 {
            uniforms.colorMix = Float(step) / 20
            uniforms.fractalIterations = Int32(step)
            let dragged = switches.observe(uniforms, drivers: ShaderParameterDrivers(), at: Double(step) / 60)
            #expect(dragged?.cacheKey == first.cacheKey)
        }
        // A flipped switch asks for its own at once; flipped back, for the first again.
        uniforms.shadowsEnabled = 0
        let off = switches.observe(uniforms, drivers: ShaderParameterDrivers(), at: 1)
        #expect(off?.words[word(\.shadowsEnabled)] == 0)
        #expect(off?.cacheKey != first.cacheKey)
        uniforms.shadowsEnabled = 1
        #expect(switches.observe(uniforms, drivers: ShaderParameterDrivers(), at: 2)?.cacheKey == first.cacheKey)
    }

    @Test("A switch something keeps flipping becomes a uniform, until it is quiet or a scene loads")
    func drivenSwitch() throws {
        var switches = FirstCompileSwitches()
        var uniforms = Uniforms()
        var keys = Set<String>()
        for frame in 0..<200 {
            uniforms.shadowsEnabled = Int32(frame % 2)
            let result = switches.observe(uniforms, drivers: ShaderParameterDrivers(), sceneGeneration: 1,
                                          at: Double(frame) / 60)
            keys.insert(try #require(result).cacheKey)
        }
        // Both values, then the plan without the switch.
        #expect(keys.count == 3)
        let live = switches.observe(uniforms, drivers: ShaderParameterDrivers(), sceneGeneration: 1, at: 4)
        #expect(live?.words[word(\.shadowsEnabled)] == nil)
        #expect(live?.words[word(\.fractalType)] != nil)

        let loaded = switches.observe(uniforms, drivers: ShaderParameterDrivers(), sceneGeneration: 2, at: 5)
        #expect(loaded?.words[word(\.shadowsEnabled)] == 1)
    }

    @Test("Music on a transform's strength keeps the transform count live from the first draw")
    func declaredDriver() throws {
        let count = word(\.spaceWarpStack.count)
        var switches = FirstCompileSwitches()
        var drivers = ShaderParameterDrivers()
        let still = switches.observe(Uniforms(), drivers: drivers, at: 0)
        #expect(still?.words[count] == 0)
        drivers.mappings = [MusicReactiveMapping(target: .spaceWarp0, source: .bass, amount: 1, isEnabled: true)]
        let driven = switches.observe(Uniforms(), drivers: drivers, at: 0.1)
        #expect(try #require(driven).words[count] == nil)
        #expect(driven?.words[word(\.shadowsEnabled)] == 0)
    }

    #if os(macOS)
    @Test("The switches read from settings equal those of the frame's uniforms, in every bundled scene")
    func predictedFromSettings() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Threshold/Examples")
        let files = try #require(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "thresh" }
        #expect(files.count > 50)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        for file in files {
            let preset = try SceneFileCodec.decode(FractalPreset.self, from: Data(contentsOf: file), decoder: decoder)
                .resolved(in: .shipped).scene
            let live = RenderSettings()
            live.withPersistenceSuppressed { preset.apply(to: live) }
            let settings = live.snapshot()
            let identity = matrix_identity_float4x4
            let frame = assembleUniforms(settings: settings, effectiveScale: 0.7, time: 3, platform: UniformsPlatformInputs(
                projectionMatrix: identity, modelViewMatrix: identity, inverseModelViewMatrix: identity,
                modelToWorldMatrix: identity, boundSpaceWorldToLocalMatrix: identity,
                maxViewDistance: 40, coneMarchScale: 0, pixelFootprintPerDist: 0,
                safetyBubbleRadiusMeters: settings.safetyBubbleRadius, handField: .off,
                precomputedFractal: PrecomputedFractalParams(), precomputedLighting: PrecomputedLighting(),
                precomputedAudio: PrecomputedAudio(), precomputedFog: PrecomputedFog(),
                colorScheme: settings.colorSchemeParams, floorPlane: .zero, floorCenterRadius: .zero,
                benchCollectSteps: 1, benchAblate: 2, passthroughBackground: 1,
                boundingFogEnabled: Int32(settings.boundingShapeFogMode), boundingShadowDepth: 0,
                boundingShapeType: settings.boundingShapeType, boundingShapeCenter: .zero,
                boundToSpaceMode: settings.resolvedBoundToSpaceMode, boundSpaceSize: settings.boundSpaceSize,
                boundAmbientStrength: 0))
            let predicted = ShaderParameterLayout.capture(FirstCompileSwitches.uniforms(
                for: settings, platform: .init(benchCollectSteps: 1, benchAblate: 2, passthroughBackground: true)))
            let actual = ShaderParameterLayout.capture(frame)
            let wrong = ShaderParameterLayout.switchWords.filter { predicted[$0] != actual[$0] }
            #expect(wrong.isEmpty, "\(preset.name)")
        }
    }
    #endif
}
