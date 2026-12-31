import Foundation
import Metal
import Testing
import VerifiedEngine
import simd
@testable import Threshold

/// The Bake button while the Verified Engine draws.
@Suite("Verified Engine, Bake", .serialized)
struct VerifiedEngineBakeTests {
    @Test("Bake compiles the shape's values in, lasts while they stay and the viewer moves, and draws the same picture")
    func bakes() async throws {
        guard let rig = try await FoveatedUpscaleTests.rig(.bgra8Unorm_srgb) else { return }
        let driver = EngineTrialDriver(); driver.announce = { _ in }
        var settings = rig.scene.settings, uniforms = rig.eyes().uniforms.0
        var press: UInt64 = 7   // pressed before this engine was there
        func wait(for level: ShaderStatus.Level) async throws -> EngineTrial {
            let deadline = Date().addingTimeInterval(30)
            while true {
                if let trial = driver.prepare(for: settings, uniforms, bakeRequest: press, device: rig.device), driver.shaderStatus == ShaderStatus(level: level) { return trial }
                try #require(Date() < deadline, "not \(level) within 30 s, but \(driver.shaderStatus)")
                try await Task.sleep(nanoseconds: 5_000_000)
            }
        }
        func picture(_ trial: EngineTrial) async throws -> [SIMD4<Float>] {
            let size = 256, color = try rig.scene.arrayTexture(.bgra8Unorm_srgb, width: size, height: size), depth = try rig.scene.arrayTexture(.depth32Float, width: size, height: size)
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = color; pass.colorAttachments[0].loadAction = .clear; pass.colorAttachments[0].storeAction = .store
            pass.depthAttachment.texture = depth; pass.depthAttachment.loadAction = .clear; pass.depthAttachment.storeAction = .store
            try await rig.scene.run { try trial.encode(uniforms, into: pass, to: $0) }
            return try await rig.scene.readColor(color, slice: 0, width: size, height: size).pixels
        }
        let live = try await picture(wait(for: .ready))
        #expect(Set(live.map(\.x)).count > 10)

        press += 1
        let baked = try await picture(wait(for: .baked))
        let off = zip(live, baked).count { simd_reduce_max(abs($0 - $1)) > 0.02 }
        #expect(off < live.count / 200, "\(off) of \(live.count) pixels differ")

        // The viewer steps aside: still baked, at once.
        uniforms.inverseModelViewMatrix[3].x += 0.5
        #expect(driver.prepare(for: settings, uniforms, bakeRequest: press, device: rig.device) != nil && driver.shaderStatus.level == .baked)
        // A value of the shape changes: live again at once, and it stays so.
        let changed = RenderSettings(); changed.foldingLimit = settings.foldingLimit + 0.05; changed.targetFoldingLimit = changed.foldingLimit; settings = changed.snapshot()
        for _ in 0..<3 { #expect(driver.prepare(for: settings, uniforms, bakeRequest: press, device: rig.device) != nil && driver.shaderStatus == ShaderStatus(level: .ready)) }
        // Until Bake is pressed again.
        press += 1
        _ = try await wait(for: .baked)
        // An added atmosphere: the scene without it stands in, and is not called baked.
        var config = SurfaceEffectConfig.standard; config.setAtmosphere(BundledAtmosphereEffects.heightFog)
        changed.surfaceEffect = config; settings = changed.snapshot()
        #expect(driver.prepare(for: settings, uniforms, bakeRequest: press, device: rig.device) != nil)
        #expect(driver.shaderStatus == ShaderStatus(level: .compiling, isBuilding: true))
    }

    @Test("Adaptive Sampling takes over while the scene goes on, and a headset's eyes keep their picture, depth, Convolution and outline")
    @MainActor func adaptiveSampling() async throws {
        let preset = try #require(PresetManager.bundledPresetsForBenchmark().first { $0.name == "Forward" })
        guard let scene = try await StereoSceneFixture.make(colorFormat: .bgra8Unorm_srgb, configure: { preset.resolved(in: EffectCatalog.current(library: [])).scene.apply(to: $0, includePerformance: false, resetEnvironment: true) }) else { return }
        let eyes = scene.eyes(head: SIMD3(0.2, 0.3, 2), yaw: 0.12), u = [eyes.uniforms.0, eyes.uniforms.1], map = try scene.rateMap(layers: FoveatedUpscaleTests.layers(quality: 1)), driver = EngineTrialDriver(); driver.announce = { _ in }
        // On only for as long as the driver looks, so that no other test draws with it.
        func prepare(_ isOn: Bool) -> EngineTrial? { EngineTrialSwitch.shared.adaptiveSampling = isOn; defer { EngineTrialSwitch.shared.adaptiveSampling = false }; return driver.prepare(for: scene.settings, u[0], device: scene.device) }
        func ready(_ isOn: Bool) async throws -> EngineTrial {
            let deadline = Date().addingTimeInterval(60)
            while true {
                let trial = prepare(isOn); if let trial, driver.shaderStatus == ShaderStatus(level: .ready) { return trial }
                if isOn { #expect(trial != nil, "the scene must go on while the program is made") }
                try #require(Date() < deadline, "\(driver.shaderStatus)"); try await Task.sleep(nanoseconds: 5_000_000)
            }
        }
        #expect(!EngineTrialSwitch.shared.adaptiveSampling)
        let pipeline = try StereoConvolutionFilter.buildPipeline(device: scene.device, format: .bgra8Unorm_srgb), effect = try #require(StereoConvolutionFilter().prepare(scene.settings.convolutionEffect, edge: SIMD4(1, 0.6, 0.1, 0.07)))
        let sizes = (0..<2).map { map.physicalSize(layer: $0) }, side = scene.screenSize
        func pictures(_ trial: EngineTrial) async throws -> [(plain: [SIMD4<Float>], filtered: [SIMD4<Float>], depth: [Float])] {
            let color = try scene.arrayTexture(.bgra8Unorm_srgb, width: side, height: side), depth = try scene.arrayTexture(.depth32Float, width: side, height: side), out = try scene.arrayTexture(.bgra8Unorm_srgb, width: side, height: side)
            let views = (0..<2).map { k in EyeView(sceneFromEye: u[k].inverseModelViewMatrix, projection: u[k].projectionMatrix, width: sizes[k].width, height: sizes[k].height, viewer: SIMD3(0.2, 0.3, 2), rates: map, layer: k, far: u[k].maxViewDistance) }
            try await scene.run { command in
                try trial.encode(views, to: command)
                for k in 0..<2 {
                    let pass = MTLRenderPassDescriptor(); pass.colorAttachments[0].texture = color; pass.colorAttachments[0].slice = k; pass.colorAttachments[0].loadAction = .clear; pass.colorAttachments[0].storeAction = .store
                    pass.depthAttachment.texture = depth; pass.depthAttachment.slice = k; pass.depthAttachment.loadAction = .clear; pass.depthAttachment.clearDepth = 0; pass.depthAttachment.storeAction = .store
                    try EngineTrial.show(eye: k, views[k], in: pass, with: trial.renderer, to: command)
                    try #require(StereoConvolutionFilter.encode(commandBuffer: command, source: color, sourceSlice: k, destination: out, destinationSlice: k, region: MTLRegionMake2D(0, 0, sizes[k].width, sizes[k].height), effect: effect, pipeline: pipeline, clearAlpha: 1))
                }
            }
            var made: [(plain: [SIMD4<Float>], filtered: [SIMD4<Float>], depth: [Float])] = []
            for k in 0..<2 { let (w, h) = (sizes[k].width, sizes[k].height)
                made.append((try await scene.readColor(color, slice: k, width: w, height: h).pixels, try await scene.readColor(out, slice: k, width: w, height: h).pixels, try await scene.readDepth(depth, slice: k, width: w, height: h))) }
            return made
        }
        let whole = try await pictures(ready(false)), sampled = try await pictures(ready(true)), again = try await pictures(ready(false))
        func far(_ a: [SIMD4<Float>], _ b: [SIMD4<Float>]) -> Double { Double(zip(a, b).count { simd_reduce_max(abs($0 - $1)) > 16.0 / 255 }) / Double(a.count) }
        for k in 0..<2 {
            #expect(Set(whole[k].plain.map(\.x)).count > 20 && whole[k].plain != sampled[k].plain, "eye \(k)")
            #expect(sampled[k].plain.allSatisfy { $0.w == 1 } && sampled[k].depth.allSatisfy { $0 > 0 }, "eye \(k) has pixels nobody drew")
            let plain = far(whole[k].plain, sampled[k].plain), filtered = far(whole[k].filtered, sampled[k].filtered), depth = Double(zip(whole[k].depth, sampled[k].depth).count { abs($0 - $1) > 0.05 * $0 }) / Double(whole[k].depth.count)
            print("adaptive sampling, eye \(k): \(plain) of pixels differ, \(filtered) filtered, \(depth) in depth")
            #expect(plain < 0.015 && filtered < 0.05 && depth < 0.005 && far(whole[k].plain, whole[k].filtered) > 0.05, "eye \(k): \(plain) \(filtered) \(depth)")
            #expect(far(whole[k].plain, again[k].plain) == 0, "eye \(k), off again")
        }
    }
}
