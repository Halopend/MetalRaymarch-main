import CoreGraphics
import Foundation
import ImageIO
import Metal
import Testing
import VerifiedEngine
import simd
@testable import Threshold

/// The app's Mandelbulb in the Verified Engine, nearer and nearer, with Zoom to Surface off and on.
/// With TEST_RUNNER_MANDELBULB_PICTURES set to a folder, the pictures are kept there.
@Suite("Mandelbulb, Zoom to Surface", .usesSharedStore, .serialized)
@MainActor
struct MandelbulbZoomTests {
    /// How far out the surface is in a direction, in double precision.
    private static func ground(_ out: SIMD3<Double>, _ p: FormulaParams) -> Double {
        func value(_ i: Int) -> Double { Double(FormulaCatalog.getParam(p, index: i)) }
        let power = value(0), turn = value(4), cosine = value(5) > 0.5; var t = 3.0
        for _ in 0..<4000 {
            let c = t * out; var z = c, stretch = 1.0
            for _ in 0..<26 where simd_length_squared(z) < 4 {
                let r = simd_length(z), across = (z.x * z.x + z.y * z.y).squareRoot(), high = power * (cosine ? atan2(across, z.z) : atan2(z.z, across)), round = power * atan2(z.y, z.x) + turn
                stretch = power * pow(r, power - 1) * stretch + 1
                let flat = cosine ? sin(high) : cos(high), up = cosine ? cos(high) : sin(high); z = pow(r, power) * SIMD3(flat * cos(round), flat * sin(round), up) + c
            }
            let r = simd_length(z); if r < 1 { break }; let e = 0.5 * r * log(r) / stretch; t -= 0.5 * e; if e < 1e-12 { break }
        }
        return t
    }

    @Test("It is drawn at every zoom, with Zoom to Surface off and on")
    func zooms() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let folder = ProcessInfo.processInfo.environment["MANDELBULB_PICTURES"].map { URL(fileURLWithPath: $0) }
        // As it is picked from the list. A scene with transforms or mirrors keeps the formula's own file.
        var preset = FractalPreset(name: "Mandelbulb"); preset.fractalType = .mandelbulb
        let settings = RenderSettings(); preset.resolved(in: EffectCatalog.current(library: [])).scene.apply(to: settings, includePerformance: false, resetEnvironment: true)
        // Turned, so that the view is not straight down the axis, where all of the shape runs together.
        settings.worldRotation = simd_quatf(angle: 1.1, axis: simd_normalize(SIMD3(1, 0.35, 0.2)))
        let renderer = try HeadlessRenderer(), start = settings.snapshot(), ground = Self.ground(SIMD3<Double>(start.worldRotation.inverse.act(SIMD3(0, 0, 1))), start.formulaParams)
        for zoom in [1, 50, 500, 5000] as [Float] { for refines in [false, true] {
            // The surface straight ahead stays 1.5 in front of the eye, which is at 3.
            let at = SIMD3<Float>(0, 0, Float(1.5 - Double(start.scale * zoom) * ground))
            settings.detailScale = zoom; settings.targetDetailScale = zoom; settings.position = at; settings.targetPosition = at; var s = settings.snapshot(); s.refinesSurface = refines
            let image = try #require(renderer.render(snapshot: s, pixelSize: CGSize(width: 768, height: 768))), data = try #require(image.dataProvider?.data as Data?)
            #expect(Set(stride(from: 0, to: data.count, by: 4).map { max(data[$0], data[$0 + 1], data[$0 + 2]) }).count > 8, "\(zoom) \(refines)")
            if let folder, let out = CGImageDestinationCreateWithURL(folder.appending(path: "app-\(Int(zoom))-\(refines ? "on" : "off").png") as CFURL, "public.png" as CFString, 1, nil) { CGImageDestinationAddImage(out, image, nil); #expect(CGImageDestinationFinalize(out)) }
        } }
    }

    @Test("Its programs for Zoom to Surface come with the app")
    func programs() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let trial = try EngineTrial(device: device); var plain = FractalPreset(name: "Mandelbulb"); plain.fractalType = .mandelbulb
        let bulbs = PresetManager.bundledPresetsForBenchmark().filter { $0.fractalType == .mandelbulb }; #expect(!bulbs.isEmpty); var near = 0
        for (preset, cosine) in [(plain, false), (plain, true)] + bulbs.map({ ($0, false) }) {
            let settings = RenderSettings(); preset.resolved(in: EffectCatalog.current(library: [])).scene.apply(to: settings, includePerformance: false, resetEnvironment: true)
            var s = settings.snapshot(); s.refinesSurface = true; trial.keep(Dictionary(trial.unread(s).map { ($0.key, trial.read($0)) }) { a, _ in a })
            var scene = try trial.scene(s, nil, viewer: SIMD3(0, 0, 3), head: .unknown)
            guard case .formula(let formula) = scene.nodes[0].content, formula.follows != nil else { continue }
            if cosine { scene.nodes[0].content = .formula(.mandelbulb([5: 1])) }
            near += 1; #expect(VerifiedEngine.Renderer.sources(for: scene).allSatisfy { EngineTrial.precompiled($0) != nil }, "\(preset.name), cosine \(cosine)")
        }
        #expect(near >= 3, "both forms, and Jelly Bulb")
    }
}
