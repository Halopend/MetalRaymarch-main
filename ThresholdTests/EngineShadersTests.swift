import Foundation
import Metal
import Testing
import VerifiedEngine
@testable import Threshold

/// The app's own formulas and scenes open without compiling shaders on the device.
@Suite("Verified Engine, shaders that come with the app", .usesSharedStore, .serialized)
@MainActor
struct EngineShadersTests {
    private static func snapshot(_ preset: FractalPreset, _ change: (RenderSettings) -> Void = { _ in }) -> RenderSettingsSnapshot {
        let settings = RenderSettings(); preset.resolved(in: EffectCatalog.current(library: [])).scene.apply(to: settings, includePerformance: false, resetEnvironment: true); change(settings); return settings.snapshot()
    }
    /// The app's scenes, and each of its formulas as it is picked from the list.
    private static func own() throws -> [FractalPreset] {
        let folder = try #require(Bundle.main.resourceURL), all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        let formulas = all.filter { $0.pathExtension == "threshfx" && !$0.path.contains("/VerifiedEngine/") }.compactMap { try? EmbeddedFormulaContainer.decode(fromContainerAt: $0).formula }.filter { $0.effectKind == .fractal }
        #expect(formulas.contains { $0.name == "Pseudo Knightyan" })
        let plain = FractalModelType.allCases.filter { $0 != .custom && $0 != .constructionPrimitive }.map { var p = FractalPreset(name: "\($0)"); p.fractalType = $0; return p }
        return PresetManager.bundledPresetsForBenchmark() + formulas.map(AppModel.makeCustomPreset) + plain
    }

    @Test("Every program of the app's own formulas and scenes is there")
    func complete() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let trial = try EngineTrial(device: device); var drawn = 0, missing: [String] = []
        for preset in try Self.own() {
            let flat = Self.snapshot(preset); guard EngineTrial.mayDraw(flat) else { continue }
            // Vision Pro draws a Kaleidoscope as mirrors, with a program of its own.
            var mirrored = flat; mirrored.moveKaleidoscopeIntoSpace()
            for settings in mirrored.headMirrors == nil ? [flat] : [flat, mirrored] {
                trial.keep(Dictionary(trial.unread(settings).map { ($0.key, trial.read($0)) }) { a, _ in a })
                let scene: VerifiedEngine.Scene
                // The Standard Engine draws the plain solids this one lacks, such as the box frame in Start Again.
                do { scene = try trial.scene(settings, nil, viewer: .zero, head: .unknown) } catch where settings.fractalType == .constructionPrimitive { continue }
                drawn += 1
                for (k, source) in VerifiedEngine.Renderer.sources(for: scene).enumerated() where EngineTrial.precompiled(source) == nil {
                    missing.append("\(preset.name): \(["own", "shape", "look"][k])\(settings.headMirrors == nil ? "" : " behind mirrors")")
                }
            }
        }
        #expect(drawn > 40); #expect(missing.isEmpty, "\(missing.count) of \(drawn): \(missing.sorted().joined(separator: ", "))")
    }

    @Test("Clowning Around gets the steps its look is made with")
    func clowningAround() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let trial = try EngineTrial(device: device), preset = try #require(PresetManager.bundledPresetsForBenchmark().first { $0.name == "Clowning Around" }), settings = Self.snapshot(preset)
        #expect(EngineTrial.mayDraw(settings))
        trial.keep(Dictionary(trial.unread(settings).map { ($0.key, trial.read($0)) }) { a, _ in a })
        guard case .formula(let formula) = try trial.scene(settings, nil, viewer: .zero, head: .unknown).nodes[0].content else { Issue.record("no formula"); return }
        #expect(formula.steps?.start == 0.05); #expect(formula.facing != nil && formula.crossing != nil && formula.fewer != nil)
    }

    @Test("Every surface effect of the app is there for any scene, also with one of its atmospheres")
    func effects() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let trial = try EngineTrial(device: device), catalog = EffectCatalog.current(library: []), preset = try #require(PresetManager.bundledPresetsForBenchmark().first { $0.name == "Pseudo Knightyan" })
        let surfaces = catalog.all(of: .surface), atmospheres = catalog.all(of: .atmosphere); var missing: [String] = []
        #expect(surfaces.count >= 5 && atmospheres.count >= 4)
        for glows in [false, true] {
            for surface in [nil] + surfaces.map(Optional.some) {
                for atmosphere in [nil] + atmospheres.map(Optional.some) {
                    var config = SurfaceEffectConfig(effect: surface); config.atmospheres = atmosphere.map { [AtmosphereLayer(effect: $0)] } ?? []
                    let settings = Self.snapshot(preset) { $0.surfaceEffect = config; $0.glowEffect = GlowEffect(enabled: glows, intensity: 1) }
                    trial.keep(Dictionary(trial.unread(settings).map { ($0.key, trial.read($0)) }) { a, _ in a })
                    let look = VerifiedEngine.Renderer.sources(for: try trial.scene(settings, nil, viewer: .zero, head: .unknown))[2]
                    if EngineTrial.precompiled(look) == nil { missing.append("\(surface?.name ?? "Standard") with \(atmosphere?.name ?? "no atmosphere")\(glows ? " and glow" : "")") }
                }
            }
        }
        #expect(missing.isEmpty, "\(missing.count): \(missing.joined(separator: ", "))")
    }

    @Test("A shader that comes with the app draws the picture that one compiled on the device draws")
    func samePicture() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let trial = try EngineTrial(device: device), preset = try #require(PresetManager.bundledPresetsForBenchmark().first { $0.name == "Pseudo Knightyan" }), settings = Self.snapshot(preset)
        trial.keep(Dictionary(trial.unread(settings).map { ($0.key, trial.read($0)) }) { a, _ in a })
        let scene = try trial.scene(settings, nil, viewer: SIMD3(0, 0, 3), head: .unknown), camera = Camera(eye: SIMD3(0, 0, 3)), side = 200
        func picture(_ renderer: VerifiedEngine.Renderer) throws -> [UInt8] {
            try renderer.render(scene, camera: camera, width: side, height: side)
            return Array(UnsafeRawBufferPointer(start: renderer.picture.contents(), count: side * side * 4))
        }
        let shipped = try picture(trial.renderer), compiled = try picture(VerifiedEngine.Renderer(device: device))
        #expect(Set(shipped).count > 20); #expect(zip(shipped, compiled).allSatisfy { abs(Int($0) - Int($1)) <= 1 })
    }

    @Test("The number of passes is written into the program, unless music moves it")
    func fixedPasses() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let trial = try EngineTrial(device: device), preset = try #require(PresetManager.bundledPresetsForBenchmark().first { $0.name == "Pseudo Knightyan" })
        var settings = Self.snapshot(preset), asked: [Bool] = []
        trial.keep(Dictionary(trial.unread(settings).map { ($0.key, trial.read($0)) }) { a, _ in a })
        // The program that reads the number comes with the app, so it draws at once while the other is made.
        _ = try trial.choose(settings, nil, viewer: .zero) { scene, options in asked.append(options.fixesPasses); _ = try? trial.renderer.prepare(scene, options: options) }
        #expect(try trial.choose(settings, nil, viewer: .zero) { _, options in asked.append(options.fixesPasses) }); #expect(asked == [false, true])
        var mapping = MusicReactiveTarget.iterations.defaultMapping(for: settings.fractalType); mapping.isEnabled = true; settings.shaderParameterDrivers.mappings = [mapping]
        #expect(settings.bakedIterations == nil)
        #expect(try trial.choose(settings, nil, viewer: .zero) { _, options in asked.append(options.fixesPasses) }); #expect(asked == [false, true], "nothing more to make")
    }

    @Test("Only a formula proven to expand is refined, by the factor its own loop has")
    func provenExpansion() {
        var box = FractalPreset(name: "Box"); box.fractalType = .mandelbox
        // The shell thins by the Fractal Scale alone, 2.8, which is less than the loop's 2.8 / 0.8.
        #expect(abs((Self.snapshot(box).provenExpansion ?? 0) - 2.8) < 1e-4)
        #expect(abs((Self.snapshot(box) { $0.minDistance = 2; $0.targetMinDistance = 2 }.provenExpansion ?? 0) - 1.4) < 1e-4, "the loop's own factor where it is the lesser")
        // An inner radius beyond 1 turns the sphere fold into a plain shrink.
        #expect(abs((Self.snapshot(box) { $0.sphereRadius = 1.5; $0.targetSphereRadius = 1.5 }.provenExpansion ?? 0) - 2.8 / 0.8 / 2.25) < 1e-4)
        #expect(abs((Self.snapshot(box) { $0.fractalScale = -2; $0.targetFractalScale = -2 }.provenExpansion ?? 0) - 2) < 1e-4)
        #expect(Self.snapshot(box) { $0.fractalScale = 0.9; $0.targetFractalScale = 0.9; $0.minDistance = 0.5; $0.targetMinDistance = 0.5 }.provenExpansion == nil, "its shell would thicken")
        #expect(Self.snapshot(box) { $0.fractalScale = 0.8; $0.targetFractalScale = 0.8 }.provenExpansion == nil, "it does not expand")
        #expect(Self.snapshot(box) { $0.sphereProjectionEnabled = true; $0.sphereProjectionBlend = 0.5 }.provenExpansion == nil)
        #expect(Self.snapshot(box) { $0.sphereProjectionEnabled = true; $0.sphereProjectionBlend = 0 }.provenExpansion != nil)
        for type in FractalModelType.allCases where type != .mandelbox {
            var other = FractalPreset(name: "\(type)"); other.fractalType = type
            var settings = Self.snapshot(other); settings.refinesSurface = true
            #expect(settings.provenExpansion == nil && settings.surfaceRefinement == nil, "\(type)")
        }
        var settings = Self.snapshot(box)
        #expect(!settings.refinesSurface && settings.surfaceRefinement == nil, "the switch is off")
        settings.refinesSurface = true
        #expect(settings.surfaceRefinement.map { abs($0.rate - 2.8) < 1e-4 && $0.most == min(SurfaceRefinement.most, 24 - settings.fractalIterations) } == true)
        // Nothing to add where the scene already has all the iterations the control allows.
        var full = Self.snapshot(box) { $0.fractalIterations = 24 }; full.refinesSurface = true; #expect(full.surfaceRefinement == nil)
    }

    @Test("Zoom to Surface gives the engine the eye and the proven rate as values: the scene keeps its own iterations, and no zoom compiles")
    func refinesWithoutCompiling() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        var box = FractalPreset(name: "Box"); box.fractalType = .mandelbox
        let trial = try EngineTrial(device: device); var asked: [Bool] = []
        func settings(_ zoom: Float, refines: Bool, _ change: (RenderSettings) -> Void = { _ in }) -> RenderSettingsSnapshot {
            var settings = Self.snapshot(box) { $0.detailScale = zoom; $0.targetDetailScale = zoom; change($0) }; settings.refinesSurface = refines
            trial.keep(Dictionary(trial.unread(settings).map { ($0.key, trial.read($0)) }) { a, _ in a }); return settings
        }
        func values(_ settings: RenderSettingsSnapshot, eye: SIMD3<Float>) throws -> [Float] {
            guard case .formula(let formula) = try trial.scene(settings, nil, viewer: eye, head: .unknown).nodes[0].content else { throw CocoaError(.featureUnsupported) }
            return formula.values
        }
        let eye = SIMD3<Float>(0.2, -0.1, 0.03), off = settings(50, refines: false), on = settings(50, refines: true), saved = Float(on.fractalIterations)
        // Off, the engine is told nothing more than today, wherever the eye is.
        #expect(try values(off, eye: eye)[27...].allSatisfy { $0 == 0 }); #expect(try values(off, eye: eye)[0] == saved)
        let told = try values(on, eye: eye)
        let plain = try values(off, eye: eye)
        #expect(told[0] == saved && Array(told[..<27]) == Array(plain[..<27]), "the scene's own values stay")
        #expect(Array(told[27...]) == [eye.x, eye.y, eye.z, SurfaceRefinement.reach, 1 / log(Float(2.8)), Float(min(SurfaceRefinement.most, 24 - on.fractalIterations))])
        #expect(on.fractalIterations == off.fractalIterations && on.bakedIterations == off.bakedIterations)
        // With a transform between the eye and the shape, their distance is not the shape's own: nothing is added.
        let bent = settings(50, refines: true) { $0.spaceWarpStack = [SpaceWarpOpValue(kind: .twist)] }
        #expect(!bent.warpSteps.isEmpty); #expect(try values(bent, eye: eye)[27...].allSatisfy { $0 == 0 })
        // The program that reads the number draws every depth, and it comes with the app: nothing is asked for.
        _ = try trial.choose(off, nil, viewer: eye) { scene, options in _ = try? trial.renderer.prepare(scene, options: options) }
        _ = try trial.choose(off, nil, viewer: eye) { scene, options in _ = try? trial.renderer.prepare(scene, options: options) }
        for zoom in [1, 2, 25, 300, 4096, 300, 2] as [Float] {
            #expect(try trial.choose(settings(zoom, refines: true), nil, viewer: eye / zoom) { _, options in asked.append(options.fixesPasses) }, "\(zoom)")
        }
        #expect(asked.isEmpty, "\(asked)")
    }

    @Test("A formula opens while the Standard Engine's shader for it still compiles")
    func opensAtOnce() async throws {
        let was = EngineTrialSwitch.shared.enabled; EngineTrialSwitch.shared.enabled = true
        defer { EngineTrialSwitch.shared.enabled = was }
        let app = AppModel(); Self.apps.append(app); app.pendingSceneEditsBackupTask?.cancel()
        let preset = try #require(PresetManager.bundledPresetsForBenchmark().first { $0.name == "Pseudo Knightyan" })
        var isCompiling = false, isDone = false
        app.prepareSurfaceEffectHandler = { @MainActor _, _ in isCompiling = true; while !isDone { try await Task.sleep(for: .milliseconds(20)) } }
        app.activateEmbeddedFormulaHandler = { @MainActor _ in }
        app.loadStaticScene(preset, options: [])
        for _ in 0..<3000 where !(isCompiling && app.renderSettings.fractalType == .custom) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(app.renderSettings.fractalType == .custom && app.activeEmbeddedFormula?.name == "Pseudo Knightyan")
        #expect(isCompiling && app.awaitsStandardShader && app.renderSettings.snapshot().lacksShader)
        #expect(app.customFormulaCompileStatus == nil)
        isDone = true
        for _ in 0..<3000 where app.awaitsStandardShader { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!app.awaitsStandardShader)
    }
    private static var apps: [AppModel] = []
}
