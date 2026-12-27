import Foundation
import Metal
import Testing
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
}
