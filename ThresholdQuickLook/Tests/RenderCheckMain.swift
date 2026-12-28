import Foundation
import Metal
import CoreGraphics
import ImageIO
import simd

// Render regression check for the Quick Look extension.
//
// Compiled + run by Scripts/ql_render_check.sh, which links the SAME source
// closure the appex ships (derived from wire_quicklook.rb) plus a prebuilt
// metallib (via the THRESHOLD_QL_METALLIB env seam in HeadlessRenderer). It
// exercises the REAL extension render path — HeadlessRenderer.render(preset:)
// including the runtime embedded-DE compile — over every bundled FractalPreset
// document (.thresh, plus the legacy .threshscene and .threshmp):
//   * ALL must render (non-nil): guards against a closure/compile/GPU
//     regression that would make previews fall back or crash.
//   * the well-framed allowlist must render NON-BLACK: guards against a camera/
//     uniform-packing regression that would silently blank previews.
// Built-in fractals render from the metallib (THRESHOLD_QL_METALLIB, built from
// Shaders.metal); embedded-DE scenes compile from EmbeddedMetalSources (the
// generated snapshot in the closure) — the same dual-source split as the appex.
// So a Shaders.metal edit not mirrored into EmbeddedMetalSources is caught for
// built-in scenes but not embedded ones.
// The allowlist is empirical (mean luminance comfortably > black from the fixed
// camera). Scenes off it may legitimately be black from the fixed start camera
// (authored for gesture navigation), so they're only checked for non-nil.
//
// Exit non-zero on any failure. Usage: render-check <scenesDir>

@main
struct RenderCheck {

    // Scenes that render clearly non-black from the extension's fixed camera.
    // Entries must match a scene-file stem EXACTLY — the drift guard below fails
    // the gate when a rename (e.g. the hash-suffixing dedupe) strands an entry,
    // because a stranded entry silently shrank blackness coverage instead.
    // Measured 2026-10-15 (Apple M1 Pro, gate run): every entry below is ≥19.6
    // mean luminance. Removed there: "Spiky" (2.1) and "Fractal_Cartoon_F7A845E9"
    // (11.9) — both render near-black today and belong off the list (checked
    // non-nil like the rest) unless re-framed.
    // 2026-12-03: "Twilight Mandelbox" was renamed to "Mandelbox_Twillight"; "Box",
    // "Bright Preset", "Inverted Kleinian", "Metallic Pink", "Orbit Density",
    // "Pseudo_Kleinian_880ABBF6" and "Wave_Rail_B4234FA7" left the bundled scenes.
    // 2026-12-28: "Mandelbox_Twillight" left the bundled scenes too.
    static let wellFramed: Set<String> = [
        "Pulsing", "ave", "Kettle_8FF3A67F", "Pseudo_Knightyan_F2F53E77",
        "Vampire", "Blooming blue",
    ]
    static let blackThreshold = 12.0   // mean luminance (0-255)

    static func main() {
        let scenesDir = CommandLine.arguments.count > 1
            ? CommandLine.arguments[1]
            : "Threshold/Examples/Scenes"

        // GitHub's macOS runners expose an "Apple Paravirtual device" that cannot
        // build every pipeline; see the skips below. Native hosts stay strict.
        let deviceName = MTLCreateSystemDefaultDevice()?.name ?? "(no device)"
        let isVirtualizedGPU = deviceName.localizedCaseInsensitiveContains("paravirtual")
            || deviceName.localizedCaseInsensitiveContains("virtual")

        // Nil only on a virtualized GPU that has the metallib and its functions
        // but cannot build the general raymarch pipeline: since December 2026
        // makeRenderPipelineState returns nothing there, and the system log says
        // "Failed to create descriptor buffer". Scenes are then still decoded and
        // resolved, and reported as SKIPPED instead of rendered. A missing
        // metallib or function (`Failure`) fails the gate on every host.
        var renderer: HeadlessRenderer?
        do {
            renderer = try HeadlessRenderer()
        } catch {
            let isPipelineFailure = !(error is HeadlessRenderer.Failure)
            guard isVirtualizedGPU && isPipelineFailure else {
                FileHandle.standardError.write("FAIL: HeadlessRenderer unavailable: \(error)\n".data(using: .utf8)!)
                exit(2)
            }
            print("⚠️ This virtualized GPU cannot build the raymarch pipeline (\(error)): NOTHING is rendered here")
        }

        if ProcessInfo.processInfo.environment["THRESHOLD_QL_SEED_TRANSFORMS_ONLY"] == "1" {
            guard let renderer else {
                FileHandle.standardError.write("FAIL: the seed/transform fixtures need a GPU that can render\n".data(using: .utf8)!)
                exit(2)
            }
            runSeedTransformChecks(renderer)
            return
        }

        let fm = FileManager.default
        // Canonical `.thresh` plus the legacy `.threshscene` / `.threshmp`
        // aliases all decode as FractalPreset and take the identical live
        // render(preset:) path in the shipping extensions.
        let files = ((try? fm.contentsOfDirectory(atPath: scenesDir)) ?? [])
            .filter {
                $0.hasSuffix(".thresh") || $0.hasSuffix(".threshx") || $0.hasSuffix(".threshscene") || $0.hasSuffix(".threshmp")
            }
            .sorted()
        guard !files.isEmpty else {
            FileHandle.standardError.write("FAIL: no scene files in \(scenesDir)\n".data(using: .utf8)!)
            exit(2)
        }

        // Allowlist-drift guard: a wellFramed entry that matches no scene stem is
        // a silent no-op — it shrank blackness coverage without any signal (the
        // hash-suffixing scene rename produced exactly that). Fail loudly instead.
        let stems = Set(files.map { ($0 as NSString).deletingPathExtension })
        let stranded = wellFramed.subtracting(stems).sorted()
        guard stranded.isEmpty else {
            for name in stranded {
                FileHandle.standardError.write("FAIL: allowlist entry \"\(name)\" matches no scene stem in \(scenesDir) — repair or remove it in RenderCheckMain.swift (renamed scenes carry a hash suffix)\n".data(using: .utf8)!)
            }
            exit(2)
        }

        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        var failures: [String] = []
        var skipped: [String] = []
        var ok = 0

        // The paravirtual device also returns nil (with no NSError — Swift
        // surfaces it as `nilError`) from makeRenderPipelineState for
        // RUNTIME-compiled custom-DE libraries, so every embedded-DE scene
        // "renders nil" there while rendering correctly on any native Mac. The
        // runtime compile itself is still covered on CI by
        // EmbeddedFormulaCompileTests (library stage). On such a host a custom
        // scene's nil render is reported as SKIPPED, loudly, instead of failing
        // the gate for a GPU the runner cannot provide. Native hosts stay strict.
        print("MTLDevice: \(deviceName)\(isVirtualizedGPU ? "  [virtualized GPU: custom-DE pipeline failures are skipped]" : "")")

        for f in files {
            let name = (f as NSString).deletingPathExtension
            let url = URL(fileURLWithPath: scenesDir).appendingPathComponent(f)
            guard let data = try? Data(contentsOf: url),
                  var preset = try? SceneFileCodec.decode(FractalPreset.self, from: data, decoder: dec) else {
                failures.append("\(name): decode failed"); continue
            }
            // As the extensions open it: a `.threshx` as it is, anything else
            // resolved against what ships with the app. A bundled scene must
            // resolve in full: a reference to nothing would ship a stand-in.
            preset.fileIsSelfContained = f.hasSuffix(".threshx")
            let opened = preset.resolved(in: .shipped)
            guard opened.missing.isEmpty else {
                failures.append("\(name): references \(opened.missing.map { "\($0.kind.rawValue) \($0.id)" }.joined(separator: ", ")), which does not ship with the app")
                continue
            }
            preset = opened.scene
            guard let renderer else { skipped.append(name); continue }
            guard let cg = renderer.render(preset: preset, pixelSize: CGSize(width: 512, height: 512)) else {
                if isVirtualizedGPU && preset.fractalType == .custom {
                    skipped.append(name)
                    print("  skip (virtualized GPU cannot build runtime custom-DE pipelines)  \(name)")
                } else {
                    failures.append("\(name): render returned nil (\(preset.fractalType))")
                }
                continue
            }
            // THRESHOLD_QL_PNG_DIR: dump each render as a PNG for visual inspection.
            if let pngDir = ProcessInfo.processInfo.environment["THRESHOLD_QL_PNG_DIR"] {
                let dest = URL(fileURLWithPath: pngDir).appendingPathComponent("\(name).png")
                try? fm.createDirectory(atPath: pngDir, withIntermediateDirectories: true)
                if let cgDest = CGImageDestinationCreateWithURL(dest as CFURL, "public.png" as CFString, 1, nil) {
                    CGImageDestinationAddImage(cgDest, cg, nil)
                    CGImageDestinationFinalize(cgDest)
                }
            }
            let lum = meanLuminance(cg)
            if wellFramed.contains(name) && lum < blackThreshold {
                failures.append("\(name): expected non-black, mean luminance \(String(format: "%.1f", lum)) < \(blackThreshold)")
            } else {
                ok += 1
                print(String(format: "  ok  lum=%6.1f  %@", lum, name))
            }
        }

        print("\nchecked \(files.count) scenes; \(ok) ok; \(skipped.count) skipped; \(failures.count) failure(s)")
        if !skipped.isEmpty {
            print("  ⚠️ SKIPPED \(skipped.count) scene(s) on a virtualized GPU — not rendered here; run the gate on a native Mac to cover them:")
            for x in skipped { print("     \(x)") }
        }
        for x in failures { print("  FAIL \(x)") }
        exit(failures.isEmpty ? 0 : 1)
    }

    /// Opt-in image fixtures for comparing seed/transform optimizations with a
    /// saved baseline. Uses only established model APIs so this same test file
    /// can be copied into an older source snapshot. The ordinary scene suite is
    /// unchanged unless THRESHOLD_QL_SEED_TRANSFORMS_ONLY=1 is supplied.
    static func runSeedTransformChecks(_ renderer: HeadlessRenderer) {
        struct Fixture {
            let name: String
            let seed: FractalPrimitiveKind
            let ops: [SpaceWarpOpValue]
            var size: Float? = nil
            var expectVisible = false
            var repeating: PrimitiveRepeat? = nil
            var scale: Float? = nil
        }
        let twist = warpOp(.twist, strength: 0.65, axis: SIMD3<Float>(0.3, 1, -0.2))
        let bend = warpOp(.bend, strength: 0.3, axis: SIMD3<Float>(0, 1, 0))
        let scaleRepeat = warpOp(.scaleRepeat, strength: 0.35, p1: 2.0)
        let mixed = [twist, warpOp(.sphereFold, strength: 0.3, p1: 0.5, p2: 1.1),
                     bend, warpOp(.scale, strength: 1.15)]
        let foldScale = [warpOp(.boxFold, strength: 1, p1: 1),
                         warpOp(.sphereFold, strength: 1, p1: 0.5, p2: 1),
                         warpOp(.scale, strength: -1.5)]
        let fixtures = [
            Fixture(name: "seed-sphere-empty", seed: .sphere, ops: [], expectVisible: true),
            Fixture(name: "seed-sphere-twist", seed: .sphere, ops: [twist]),
            Fixture(name: "seed-sphere-bend", seed: .sphere, ops: [bend]),
            Fixture(name: "seed-sphere-scale-repeat", seed: .sphere, ops: [scaleRepeat]),
            Fixture(name: "seed-sphere-mixed", seed: .sphere, ops: mixed),
            Fixture(name: "seed-box-empty", seed: .box, ops: [], expectVisible: true),
            Fixture(name: "seed-box-twist", seed: .box, ops: [twist]),
            Fixture(name: "seed-box-bend", seed: .box, ops: [bend]),
            Fixture(name: "seed-torus-empty", seed: .torus, ops: [], expectVisible: true),
            Fixture(name: "seed-torus-twist", seed: .torus, ops: [twist]),
            Fixture(name: "seed-torus-bend", seed: .torus, ops: [bend]),
            Fixture(name: "seed-torus-scale-repeat", seed: .torus, ops: [scaleRepeat]),
            Fixture(name: "seed-icosahedron-empty", seed: .icosahedron, ops: [], expectVisible: true),
            Fixture(name: "seed-mandelbox-empty", seed: .mandelboxSeed, ops: [], expectVisible: true),
            Fixture(name: "seed-mandelbox-repeat-3", seed: .mandelboxSeed,
                    ops: warpGroup(foldScale, iterations: 3, mode: .mandelboxRecurrence)),
            Fixture(name: "seed-mandelbox-repeat-6", seed: .mandelboxSeed,
                    ops: warpGroup(foldScale, iterations: 6, mode: .mandelboxRecurrence)),
            Fixture(name: "seed-box-circle-repeat-3", seed: .box,
                    ops: warpGroup([warpOp(.boxFold, strength: 1, p1: 1),
                                    warpOp(.circle, strength: 0.65, p1: 0.5, p2: 1),
                                    warpOp(.scale, strength: -1.2)],
                                   iterations: 3, mode: .mandelboxRecurrence)),
            // Manually specify motifs: baseline builds need no new recipe API.
            Fixture(name: "seed-box-menger-motif", seed: .box,
                    ops: [warpOp(.mengerFold), warpOp(.scale, strength: 2.6),
                          warpOp(.offsetFold, strength: 1, axis: SIMD3<Float>(-1, -1, 0)),
                          warpOp(.mengerFold)], expectVisible: true),
            Fixture(name: "seed-sphere-nested-motif", seed: .sphere,
                    ops: [warpOp(.inversion, strength: 1, p1: 1),
                          warpOp(.shells, strength: 1, p1: 3),
                          warpOp(.mirror, strength: 1)], expectVisible: true),
            Fixture(name: "seed-torus-kaleido-motif", seed: .torus,
                    ops: [warpOp(.tiling, strength: 1, p1: 3),
                          warpOp(.kaleidoscope, strength: 1, p1: 6),
                          warpOp(.twist, strength: 0.4, axis: SIMD3<Float>(0, 1, 0))], expectVisible: true),
            // The presets of the Repeat This Primitive panel, drawn whole.
            Fixture(name: "repeat-starburst", seed: .sphere, ops: [], expectVisible: true,
                    repeating: PrimitiveRepeat(), scale: 0.36),
            Fixture(name: "repeat-icosahedral-bloom", seed: .sphere, ops: [], expectVisible: true,
                    repeating: PrimitiveRepeat(polytope: .icosahedron, position: .corners, size: 0.3, levels: 4), scale: 0.45),
            Fixture(name: "repeat-sierpinski", seed: .octahedron, ops: [], expectVisible: true,
                    repeating: PrimitiveRepeat(polytope: .tetrahedron, position: .corners, size: 0.5, gap: -0.42,
                                               levels: 6, showFrom: 6), scale: 1.1),
            Fixture(name: "repeat-ring-of-rings", seed: .sphere, ops: [], expectVisible: true,
                    repeating: PrimitiveRepeat(polytope: .polygon, position: .corners, size: 0.33), scale: 0.42),
            Fixture(name: "repeat-twisted-coral", seed: .sphere, ops: [], expectVisible: true,
                    repeating: PrimitiveRepeat(size: 0.55, gap: -0.15, turn: 35, tilt: 28, levels: 6, blend: 0.18), scale: 0.36),
            Fixture(name: "repeat-corner-blocks", seed: .box, ops: [], expectVisible: true,
                    repeating: PrimitiveRepeat(position: .corners), scale: 0.26),
            Fixture(name: "repeat-kepler", seed: .sphere, ops: [], expectVisible: true,
                    repeating: PrimitiveRepeat(position: .corners, isKepler: true, size: 0.15,
                                               rules: [RepeatLevelRule(mode: .hidden)]), scale: 0.5),
            Fixture(name: "repeat-under-twist", seed: .box, ops: [twist], expectVisible: true,
                    repeating: PrimitiveRepeat(size: 0.5, levels: 3), scale: 0.3),
        ]
        // Reuse settings and the renderer across all cases: changing seed, stack
        // count/types, parameters and repeat metadata must update uniforms live.
        let settings = RenderSettings()
        FractalPreset(name: "Synthetic seed transforms").apply(to: settings, scope: .session)
        let plainMapping = settings.colorMappingMode
        settings.withPersistenceSuppressed {
            settings.fractalType = .constructionPrimitive
            settings.position = .zero
            settings.detailScale = 1
            settings.worldRotation = simd_quatf(angle: 0.38, axis: SIMD3<Float>(1, 0, 0))
                * simd_quatf(angle: 0.32, axis: SIMD3<Float>(0, 1, 0))
            settings.baseFractalIterations = 8
            settings.baseMaxRaySteps = 256
            settings.lightingPlay = false
            settings.lightingMode = .staticLight
            settings.platformEnabled = false
            settings.safetyBubbleEnabled = false
            settings.sphereProjectionEnabled = false
            settings.boundingSphereSkipEnabled = false
            settings.boundToSpaceEnabled = false
            settings.scenePrimitives = []
        }
        let fm = FileManager.default
        var failures: [String] = []
        let benchmarkFrames = min(max(Int(ProcessInfo.processInfo.environment["THRESHOLD_QL_BENCHMARK_FRAMES"] ?? "0") ?? 0, 0), 240)
        var timingResults: [[String: Any]] = []
        print("MTLDevice: \(MTLCreateSystemDefaultDevice()?.name ?? "(no device)")")
        print("Synthetic seed/transform fixtures: \(fixtures.count)")
        for fixture in fixtures {
            settings.withPersistenceSuppressed {
                var parameters = fixture.seed.bundledFormulaParams
                if let size = fixture.size { parameters.params.1 = size }
                settings.formulaParams = parameters
                settings.spaceWarpStack = fixture.ops
                settings.primitiveRepeats = fixture.repeating.map { [$0] } ?? []
                settings.colorMappingMode = fixture.repeating == nil ? plainMapping : .iterations
                settings.scale = fixture.scale ?? (fixture.seed == .mandelboxSeed ? 0.4 : 0.75)
            }
            guard let cg = renderer.render(snapshot: settings.snapshot(),
                                           pixelSize: CGSize(width: 512, height: 512)) else {
                failures.append("\(fixture.name): render returned nil")
                continue
            }
            if let pngDir = ProcessInfo.processInfo.environment["THRESHOLD_QL_PNG_DIR"] {
                let destination = URL(fileURLWithPath: pngDir).appendingPathComponent("\(fixture.name).png")
                try? fm.createDirectory(atPath: pngDir, withIntermediateDirectories: true)
                if let output = CGImageDestinationCreateWithURL(destination as CFURL, "public.png" as CFString, 1, nil) {
                    CGImageDestinationAddImage(output, cg, nil)
                    if !CGImageDestinationFinalize(output) { failures.append("\(fixture.name): PNG export failed") }
                } else {
                    failures.append("\(fixture.name): PNG destination unavailable")
                }
            }
            let luminance = meanLuminance(cg)
            if benchmarkFrames > 0 {
                var durations: [Double] = []
                for frame in 0..<(benchmarkFrames + 4) {
                    let image = renderer.render(snapshot: settings.snapshot(),
                                                pixelSize: CGSize(width: 512, height: 512),
                                                onGPUDuration: { seconds in
                        if frame >= 4 { durations.append(seconds * 1000) }
                    })
                    if image == nil { failures.append("\(fixture.name): benchmark render failed"); break }
                }
                if durations.count == benchmarkFrames, durations.allSatisfy({ $0.isFinite && $0 > 0 }) {
                    let sorted = durations.sorted()
                    let median = (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
                    let p95 = sorted[min(sorted.count - 1, Int(ceil(Double(sorted.count) * 0.95)) - 1)]
                    timingResults.append(["name": fixture.name, "frames": durations.count,
                                          "gpuMsMedian": median, "gpuMsP95": p95])
                    print(String(format: "  GPU median %.3f ms, p95 %.3f ms  %@", median, p95, fixture.name))
                } else {
                    failures.append("\(fixture.name): missing GPU timing samples")
                }
            }
            // Small isolated solids occupy less of the image than the bundled
            // scenes. This threshold rejects black frames without imposing their
            // much higher full-scene brightness on these focused fixtures.
            if fixture.expectVisible && luminance < 1.0 {
                failures.append("\(fixture.name): expected visible seed/motif, mean luminance \(luminance) < 1")
            } else {
                print(String(format: "  ok  lum=%6.1f  %@", luminance, fixture.name))
            }
        }
        print("\nrendered \(fixtures.count) seed/transform fixtures; \(failures.count) failure(s)")
        if benchmarkFrames > 0,
           let path = ProcessInfo.processInfo.environment["THRESHOLD_QL_BENCHMARK_OUT"] {
            do {
                let report: [String: Any] = ["device": MTLCreateSystemDefaultDevice()?.name ?? "unknown",
                                            "size": "512x512", "warmupFrames": 4, "fixtures": timingResults]
                try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                    .write(to: URL(fileURLWithPath: path))
            } catch { failures.append("Could not save GPU timing report: \(error)") }
        }
        for failure in failures { print("  FAIL \(failure)") }
        exit(failures.isEmpty ? 0 : 1)
    }

    /// Mean luminance (0-255) of a CGImage, sampled at 64×64 for speed.
    static func meanLuminance(_ cg: CGImage) -> Double {
        let w = 64, h = 64
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w * 4, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0 }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var sum = 0.0
        for i in stride(from: 0, to: buf.count, by: 4) {
            sum += 0.299 * Double(buf[i]) + 0.587 * Double(buf[i + 1]) + 0.114 * Double(buf[i + 2])
        }
        return sum / Double(w * h)
    }
}
