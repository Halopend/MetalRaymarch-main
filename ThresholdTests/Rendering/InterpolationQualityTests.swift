#if os(macOS)
import AppKit
import Foundation
import Metal
import QuartzCore
import Testing
import simd
@testable import Threshold

/// Compares generated frames with real renders of the same moment, on the
/// bundled scenes with the model turning. Slow, so only when asked:
/// `TEST_RUNNER_THRESHOLD_FI_EVAL=1 xcodebuild test -only-testing:ThresholdTests/InterpolationQualityTests …`
/// The report is printed; the images (true, generated, difference) are attached
/// to the test result.
/// THRESHOLD_FI_EVAL_SCENES takes names separated by "|", _DEG the turn per rendered frame,
/// _SHAPE how much the fractal's scale grows per rendered frame (0.01 is 1%), as music moves it.
@Suite("Generated frames against real ones", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["THRESHOLD_FI_EVAL"] != nil))
@MainActor
struct InterpolationQualityTests {
    @MainActor private struct Rig {
        let app: AppModel
        let renderer: ViewportRenderer
        let device: MTLDevice
        static let width = 960, height = 624

        init() throws {
            app = AppModel()
            device = try #require(MTLCreateSystemDefaultDevice())
            let layer = CAMetalLayer()
            layer.device = device
            layer.pixelFormat = .rgba16Float
            renderer = try #require(ViewportRenderer(
                device: device, appModel: app, inputController: ViewportInputAccumulator(), metalLayer: layer,
                colorPixelFormat: .rgba16Float, depthPixelFormat: .depth32Float,
                clearColor: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)))
            renderer.benchFixedTime = 5
        }

        func texture() -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float, width: Self.width, height: Self.height, mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .shared
            return device.makeTexture(descriptor: descriptor)!
        }

        func render(turn degrees: Float, from base: simd_quatf, shape: Float, into target: MTLTexture) async throws {
            app.renderSettings.fractalScale = shape
            let rotation = simd_normalize(simd_quatf(angle: degrees * .pi / 180, axis: [0, 1, 0]) * base)
            app.renderSettings.worldRotation = rotation
            app.renderSettings.targetWorldRotation = rotation
            for _ in 0..<400 {
                let frame = renderer.renderUpscaleBenchmarkFrame(
                    appModel: app, width: Self.width, height: Self.height, mode: .temporal, scale: 0.5, capture: target)
                if frame?.path == "Temporal" { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            Issue.record("Temporal never became ready")
        }

        /// Display values, 0 to 1.
        func pixels(_ texture: MTLTexture) -> [SIMD3<Float>] {
            var raw = [SIMD4<Float16>](repeating: .zero, count: texture.width * texture.height)
            texture.getBytes(&raw, bytesPerRow: texture.width * 8,
                             from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
            return raw.map {
                let c = simd_clamp(SIMD3(Float($0.x), Float($0.y), Float($0.z)), .zero, .one)
                return SIMD3(sqrt(c.x), sqrt(c.y), sqrt(c.z))
            }
        }
    }

    private static func error(_ a: [SIMD3<Float>], _ b: [SIMD3<Float>]) -> (mean: Float, bad: Float) {
        var sum: Float = 0, bad = 0
        for i in a.indices {
            let d = simd_abs(a[i] - b[i]).max()
            sum += d
            if d > 0.15 { bad += 1 }
        }
        return (sum / Float(a.count) * 100, Float(bad) / Float(a.count) * 100)
    }

    private static func save(_ images: [[SIMD3<Float>]], named name: String) {
        let w = Rig.width, h = Rig.height
        var bytes = [UInt8](repeating: 255, count: w * images.count * h * 4)
        for (n, image) in images.enumerated() {
            for y in 0..<h { for x in 0..<w {
                let i = (y * w * images.count + n * w + x) * 4
                for c in 0..<3 { bytes[i + c] = UInt8(min(max(image[y * w + x][c], 0), 1) * 255) }
            } }
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        let image = CGImage(width: w * images.count, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                            bytesPerRow: w * images.count * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        Attachment.record(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!, named: name)
    }

    @Test("Report", .timeLimit(.minutes(5)))
    func report() async throws {
        let env = ProcessInfo.processInfo.environment
        let step = env["THRESHOLD_FI_EVAL_DEG"].flatMap(Float.init) ?? 1.5
        let growth = env["THRESHOLD_FI_EVAL_SHAPE"].flatMap(Float.init) ?? 0
        let wanted = env["THRESHOLD_FI_EVAL_SCENES"].map { Set($0.split(separator: "|").map(String.init)) }
        let rig = try Rig()
        let settings = rig.app.renderSettings
        var scenes = PresetManager.bundledPresetsForBenchmark().filter { $0.embeddedFormula == nil }
        if let wanted { scenes = scenes.filter { wanted.contains($0.name) } }
        let deadline = CACurrentMediaTime() + 75
        for scene in scenes where CACurrentMediaTime() < deadline {
            scene.apply(to: settings, includePerformance: false, resetEnvironment: true, scope: .session)
            for _ in 0..<600 { settings.interpolateToTargets(deltaTime: 1.0 / 60.0) }
            let base = settings.worldRotation
            let last = 8
            let shape = settings.fractalScale
            // As shown: a rendered frame every step.
            let previous = rig.texture(), current = rig.texture(), generated = rig.texture()
            for n in 0...last {
                try await rig.render(turn: Float(n) * step, from: base, shape: shape * (1 + growth * Float(n)),
                                     into: n == last ? current : previous)
            }
            guard rig.renderer.interpolateBenchmarkFrame(previous: previous, current: current, output: generated)
            else { Issue.record("no generated frame"); continue }
            // The truth: the same turn rendered at twice the rate.
            let middle = rig.texture(), end = rig.texture()
            for n in 0...(2 * last) {
                try await rig.render(turn: Float(n) * step / 2, from: base, shape: shape * (1 + growth * Float(n) / 2),
                                     into: n == 2 * last ? end : middle)
            }
            let truth = rig.pixels(middle), made = rig.pixels(generated), now = rig.pixels(current)
            let g = Self.error(made, truth), r = Self.error(now, truth), f = Self.error(now, rig.pixels(end))
            let line = String(format: "gen %5.2f/%5.1f%%  repeat %5.2f/%5.1f%%  floor %5.2f/%5.1f%%  ",
                              g.mean, g.bad, r.mean, r.bad, f.mean, f.bad) + scene.name
            print("📐 " + line)
            let difference = zip(made, truth).map { simd_abs($0 - $1) * 3 }
            Self.save([truth, made, difference],
                      named: scene.name.replacingOccurrences(of: "/", with: "-") + ".png")
        }
    }
}
#endif
