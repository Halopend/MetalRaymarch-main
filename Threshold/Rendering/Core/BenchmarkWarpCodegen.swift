//
//  BenchmarkWarpCodegen.swift
//  Threshold
//
//  BENCHMARK-ONLY experiment (2026-12-17). Never active outside a
//  THRESHOLD_BENCHMARK=1 launch, and only then with
//  THRESHOLD_BENCHMARK_WARP_CODEGEN set:
//
//    =1       compile the full renderer from source at runtime, with the
//             scene's packed warp stack emitted as straight-line Metal: every
//             repeat group unrolled by its pass count, every operand a
//             bit-exact literal, every op a direct call of its kind's arm.
//    =source  the same runtime source compile WITHOUT the generated stack:
//             the control that separates "compiled from source at runtime"
//             from "the stack is generated".
//
//  The question it answers: does a per-scene generated stack (what the web
//  exporter's thresh_to_three.py does in GLSL) beat the bundled count-driven
//  loop plus function-constant / parameter-literal specialization?
//
//  The op count is frozen at compile time, which SpaceWarpStackModel.swift
//  forbids for live editing; a benchmark scene is frozen, and the generated
//  library is keyed by the packed stack's bytes so any change recompiles.
//

import Foundation
@preconcurrency import Metal

enum BenchmarkWarpCodegen {
    enum Mode: String { case generated = "1", source }

    static let mode: Mode? = BenchmarkMode.isActive
        ? ProcessInfo.processInfo.environment["THRESHOLD_BENCHMARK_WARP_CODEGEN"].flatMap(Mode.init(rawValue:))
        : nil

    // MARK: - Stack → Metal

    static func ops(of stack: SpaceWarpStack) -> [SpaceWarpOp] {
        var copy = stack
        let n = max(0, min(Int(stack.count), Int(kMaxSpaceWarpOps)))
        return withUnsafeBytes(of: &copy.ops) { raw in
            (0..<n).map { raw.load(fromByteOffset: $0 * MemoryLayout<SpaceWarpOp>.stride, as: SpaceWarpOp.self) }
        }
    }

    /// Hex float: bit-exact and a plain constant expression.
    private static func lit(_ v: Float) -> String {
        if v.isNaN { return "NAN" }
        if v.isInfinite { return v < 0 ? "(-INFINITY)" : "INFINITY" }
        return String(format: "%af", Double(v))
    }

    private static func literal(_ op: SpaceWarpOp) -> String {
        "SpaceWarpOp{\(op.type), \(lit(op.strength)), \(lit(op.p1)), \(lit(op.p2)), "
            + "\(lit(op.axisX)), \(lit(op.axisY)), \(lit(op.axisZ)), \(op.groupControl)}"
    }

    private struct Segment {
        var start: Int
        var length: Int      // 0 = a single ungrouped op
        var passes: Int
        var feedback: Bool
        var boxSphereScale: Bool
    }

    /// Mirrors the walk in spaceWarpStackTransform (FractalCommon.h): same
    /// group decode, same clamps, same Box/Sphere/Scale fast-path test.
    private static func segments(_ ops: [SpaceWarpOp]) -> [Segment] {
        var out: [Segment] = []
        var i = 0
        let n = ops.count
        while i < n {
            let control = Int(ops[i].groupControl)
            var length = control & Int(kSpaceWarpGroupLengthMask)
            let passes = min((control >> Int(kSpaceWarpGroupIterationShift)) & Int(kSpaceWarpGroupIterationMask),
                             Int(kMaxSpaceWarpGroupIterations))
            let feedback = (control & Int(kSpaceWarpGroupMandelboxFeedback)) != 0
            if length > 0 && passes > 0 {
                length = min(length, n - i)
                let bss = length == 3 && ops[i].type == 3 && ops[i + 1].type == 4 && ops[i + 2].type == 15
                out.append(Segment(start: i, length: length, passes: passes, feedback: feedback, boxSphereScale: bss))
                i += length
            } else {
                out.append(Segment(start: i, length: 0, passes: 1, feedback: false, boxSphereScale: false))
                i += 1
            }
        }
        return out
    }

    /// The generated replacements for spaceWarpStackTransform / Apply / DEScale.
    /// Groups are emitted only under WARP_HAS_GROUPS (as the loop does); the
    /// mask is a compile-time constant, so the other arm folds away.
    static func generatedFunctions(for ops: [SpaceWarpOp]) -> String {
        var s = "// === Generated warp stack (BenchmarkWarpCodegen): \(ops.count) op(s) ===\n"
        // Function-local constants, so every operand folds into the code.
        var decls = ""
        for (i, op) in ops.enumerated() {
            decls += "    const SpaceWarpOp kCodegenWarpOp\(i) = \(literal(op));\n"
        }
        let segs = segments(ops)

        // Transform: point + divisor in lockstep.
        s += "FORCE_INLINE SpaceTransform spaceWarpStackTransform(float3 p, FractalParams params) {\n"
        s += decls
        s += "    SpaceTransform r; r.point = p; r.deScale = 1.0f;\n"
        s += "    float3 stackOrigin = p; (void)stackOrigin;\n"
        for seg in segs {
            if seg.length == 0 {
                s += "    r = transformWarpOp(r, stackOrigin, 1.0f, kCodegenWarpOp\(seg.start));\n"
                continue
            }
            s += "    if (WARP_HAS_GROUPS) {\n"
            s += "        float3 groupOrigin = r.point; float groupOriginScale = r.deScale;\n"
            if seg.boxSphereScale {
                let (b, sp, sc) = (seg.start, seg.start + 1, seg.start + 2)
                s += "        float scaleStretch = warpScaleDEScale(r.point, kCodegenWarpOp\(sc));\n"
                for pass in 0..<seg.passes {
                    s += "        // pass \(pass)\n"
                    s += "        r.point = warpBoxFold(r.point, kCodegenWarpOp\(b));\n"
                    s += "        r = transformRadialWarpOp(r, kCodegenWarpOp\(sp), 4);\n"
                    s += "        r.deScale *= scaleStretch;\n"
                    s += "        r.point = warpScale(r.point, kCodegenWarpOp\(sc));\n"
                    if seg.feedback { s += "        r.point += groupOrigin; r.deScale += groupOriginScale;\n" }
                }
            } else {
                for pass in 0..<seg.passes {
                    s += "        // pass \(pass)\n"
                    for j in 0..<seg.length {
                        s += "        r = transformWarpOp(r, groupOrigin, groupOriginScale, kCodegenWarpOp\(seg.start + j));\n"
                    }
                    if seg.feedback { s += "        r.point += groupOrigin; r.deScale += groupOriginScale;\n" }
                }
            }
            s += "    } else {\n"
            s += "        r = transformWarpOp(r, stackOrigin, 1.0f, kCodegenWarpOp\(seg.start));\n"
            for j in 1..<seg.length {
                s += "        r = transformWarpOp(r, stackOrigin, 1.0f, kCodegenWarpOp\(seg.start + j));\n"
            }
            s += "    }\n"
        }
        s += "    return r;\n}\n"

        // Apply: point only (applyWarpOp arms), as spaceWarpStackApply.
        s += "FORCE_INLINE float3 spaceWarpStackApply(float3 p, FractalParams params) {\n"
        s += decls
        s += "    float3 stackOrigin = p; (void)stackOrigin;\n"
        for seg in segs {
            if seg.length == 0 {
                s += "    p = applyWarpOp(p, stackOrigin, kCodegenWarpOp\(seg.start));\n"
                continue
            }
            s += "    if (WARP_HAS_GROUPS) {\n"
            s += "        float3 groupOrigin = p;\n"
            for pass in 0..<seg.passes {
                s += "        // pass \(pass)\n"
                if seg.boxSphereScale {
                    s += "        p = warpBoxFold(p, kCodegenWarpOp\(seg.start));\n"
                    s += "        p = warpSphereFold(p, kCodegenWarpOp\(seg.start + 1));\n"
                    s += "        p = warpScale(p, kCodegenWarpOp\(seg.start + 2));\n"
                } else {
                    for j in 0..<seg.length {
                        s += "        p = applyWarpOp(p, groupOrigin, kCodegenWarpOp\(seg.start + j));\n"
                    }
                }
                if seg.feedback { s += "        p += groupOrigin;\n" }
            }
            s += "    } else {\n"
            for j in 0..<seg.length {
                s += "        p = applyWarpOp(p, stackOrigin, kCodegenWarpOp\(seg.start + j));\n"
            }
            s += "    }\n"
        }
        s += "    return p;\n}\n"

        // DEScale: the original walks the identical transformWarpOp chain.
        s += "FORCE_INLINE float spaceWarpStackDEScale(float3 p, FractalParams params) {\n"
        s += "    return spaceWarpStackTransform(p, params).deScale;\n}\n"
        s += "// === End generated warp stack ===\n"
        return s
    }

    // MARK: - Source

    private static let signatures = [
        "FORCE_INLINE float3 spaceWarpStackApply(float3 p, FractalParams params) {",
        "FORCE_INLINE float spaceWarpStackDEScale(float3 p, FractalParams params) {",
        "FORCE_INLINE SpaceTransform spaceWarpStackTransform(float3 p, FractalParams params) {",
    ]

    enum Failure: Error, CustomStringConvertible {
        case marker(String, Int)
        case compile(String)
        var description: String {
            switch self {
            case .marker(let m, let n): return "warp codegen: expected 1 '\(m)', found \(n)"
            case .compile(let d): return "warp codegen: compile failed: \(d)"
            }
        }
    }

    /// The renderer's own runtime source; with `ops` the three loop functions
    /// are renamed out of the way and the generated ones take their names.
    static func source(ops: [SpaceWarpOp]?, binding: SceneShaderBinding?) throws -> String {
        let formula = binding?.formula
        let (fractal, warp) = formula?.effectKind == .spaceWarp ? (nil, formula) : (formula, nil)
        var src = try CustomShaderCompiler.synthesizeSource(
            fractal: fractal, spaceWarp: warp, profile: .fragment,
            surface: binding?.surfaceEffect.customEffect)
        guard let ops else { return src }
        for sig in signatures {
            let n = src.components(separatedBy: sig).count - 1
            guard n == 1 else { throw Failure.marker(sig, n) }
        }
        // Rename the loop functions out of the way (unused, so compiled out),
        // then put the generated ones right before the first of them, where
        // every per-kind arm they call is already declared.
        for sig in signatures {
            src = src.replacingOccurrences(of: sig, with: sig.replacingOccurrences(of: "(float3 p,", with: "_loop(float3 p,"))
        }
        let first = signatures[0].replacingOccurrences(of: "(float3 p,", with: "_loop(float3 p,")
        src = src.replacingOccurrences(of: first, with: generatedFunctions(for: ops) + first)
        return src
    }

    /// FNV-1a over the packed op bytes plus the binding hash.
    static func key(ops: [SpaceWarpOp], bindingHash: String?, mode: Mode) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        var copy = ops
        copy.withUnsafeBytes { raw in for b in raw { h = (h ^ UInt64(b)) &* 0x100000001b3 } }
        for b in (bindingHash ?? "").utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return (mode == .generated ? "CG" : "CS") + String(h, radix: 16) + "_"
    }

    // MARK: - Library cache (one per key; benchmark launches see one or two)

    final class Libraries: @unchecked Sendable {
        private let lock = NSLock()
        private var ready: [String: MTLLibrary] = [:]
        private var pending: Set<String> = []

        func library(for key: String) -> MTLLibrary? {
            lock.lock(); defer { lock.unlock() }
            return ready[key]
        }

        func compileIfNeeded(key: String, device: MTLDevice, source: @escaping () throws -> String) {
            lock.lock()
            guard ready[key] == nil, !pending.contains(key) else { lock.unlock(); return }
            pending.insert(key)
            lock.unlock()
            let started = Date()
            let src: String
            do { src = try source() } catch {
                FileHandle.standardError.write(Data("🏁 [bench] FATAL \(error)\n".utf8))
                return
            }
            if let dir = ProcessInfo.processInfo.environment["THRESHOLD_BENCHMARK_PNG_DIR"] {
                try? src.write(toFile: (dir as NSString).appendingPathComponent("warp-codegen-\(key)metal.txt"),
                               atomically: true, encoding: .utf8)
            }
            let options = MTLCompileOptions()
            options.mathMode = .fast   // as CustomShaderCompiler
            device.makeLibrary(source: src, options: options) { [weak self] library, error in
                guard let self else { return }
                self.lock.lock()
                self.pending.remove(key)
                if let library { self.ready[key] = library }
                self.lock.unlock()
                let seconds = Date().timeIntervalSince(started)
                let line = library != nil
                    ? "🏁 [bench]   warp codegen library \(key) compiled in \(String(format: "%.1f", seconds))s\n"
                    : "🏁 [bench] FATAL warp codegen library \(key) failed: \(error.map { "\($0)" } ?? "?")\n"
                FileHandle.standardError.write(Data(line.utf8))
            }
        }
    }
}
