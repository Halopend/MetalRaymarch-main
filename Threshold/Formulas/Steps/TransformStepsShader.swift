import Foundation
import Synchronization
import VerifiedEngine

/// The scene's own transformations for the Verified Engine and the page's pictures, stopped partway: a formula put behind them. What
/// each one does is the app's own shader text, out of FractalCommon.h, so nothing here can differ from it. How far they have come is
/// a value like any other, and only another kind of transformation makes another program.
enum TransformStepsShader {
    /// The numbers behind those of the formula: how many transformations, the place among the steps, and the one that is under way. Then for
    /// each its own two slots, how many are in its group, and how many rounds that takes, below 0 if it adds its start.
    static func values(_ all: TransformSteps, at position: Double) -> [Float] {
        let held = min(max(position, 0), Double(all.steps.count)), whole = Int(held), part = SteppedFormula.ease(held - Double(whole)), own = part > 0 ? all.ops[all.steps[whole].op].part(part) : nil
        var v = [Float(all.ops.count), Float(whole), Float(part), own == nil ? 0 : 1] + (own.map(slots) ?? slots(.identity)).prefix(8)
        for run in all.runs { for k in 0..<run.length { v += slots(all.ops[run.first + k]) + [run.isGroup ? Float(run.length) : 0, Float(run.adds ? -run.rounds : run.rounds)] } }
        return v + [Float](repeating: 0, count: max(size - v.count, 0))
    }
    private static let stride = 18, size = 12 + stride * Int(kMaxSpaceWarpOps)

    private static func slots(_ op: SpaceWarpOpValue) -> [Float] {
        var alone = op; alone.groupID = nil; alone.isEnabled = true
        let packed = cSpaceWarpStack(from: [alone])
        // One that does nothing is not packed. In a group that adds its start it still has a place.
        guard packed.count > 0 else { return slots(.identity) }
        func list(_ o: SpaceWarpOp) -> [Float] { [Float(o.type), o.strength, o.p1, o.p2, o.axisX, o.axisY, o.axisZ, Float(o.groupControl)] }
        return list(packed.ops.0) + list(packed.ops.1)
    }

    /// `formula`, seen through the transformations as far as they have come. Its own distance is divided by how much they stretch.
    static func wrapped(_ formula: Formula, _ all: TransformSteps, at position: Double) -> Formula {
        guard !all.steps.isEmpty else { return formula }
        var f = formula; let name = name(formula, all)
        f.function = name; f.orbit = formula.orbit.map { _ in name + "_orbit" }; f.values += values(all, at: position)
        f.source = sources.withLock { known in
            if let source = known[name] { return source }
            let source = formula.source + "\n" + source(all.kinds, name: name, of: formula); known[name] = source; return source
        }
        return f
    }
    static func name(_ formula: Formula, _ all: TransformSteps) -> String { "\(formula.function)_after\(UInt32(bitPattern: all.kinds))" }
    private static let sources = Mutex<[String: String]>([:])

    private static func source(_ kinds: Int32, name: String, of formula: Formula) -> String {
        """
        namespace \(name)_file {
        constant int FC_WARP_TYPE_MASK_V = \(kinds), kSpaceWarpWideHead = \(kSpaceWarpWideHead), kSpaceWarpWideTail = \(kSpaceWarpWideTail), kSpaceWarpMobiusInvert = \(kSpaceWarpMobiusInvert), kSpaceWarpMobiusLimit = \(kSpaceWarpMobiusLimit);
        #define WARP_HAS(t) (((FC_WARP_TYPE_MASK_V >> (t)) & 1) != 0)
        struct SpaceWarpOp { int type; float strength, p1, p2, axisX, axisY, axisZ; int groupControl; };
        \(functions)
        FORCE_INLINE SpaceWarpOp slot(constant float* v) { SpaceWarpOp o; o.type = int(v[0]); o.strength = v[1]; o.p1 = v[2]; o.p2 = v[3]; o.axisX = v[4]; o.axisY = v[5]; o.axisZ = v[6]; o.groupControl = int(v[7]); return o; }
        static SpaceTransform carried(float3 p, constant float* v) {
            SpaceTransform r; r.point = p; r.deScale = 1.0f;
            const int count = int(v[0]), whole = int(v[1]); const float part = v[2]; int done = 0;
            for (int i = 0; i < count;) {
                constant float* first = v + 12 + \(stride) * i;
                const int length = max(int(first[16]), 1), rounds = int(abs(first[17])); const bool isGroup = first[16] > 0.0f, adds = first[17] < 0.0f;
                const float3 from = isGroup ? r.point : p; const float start = isGroup ? r.deScale : 1.0f;
                for (int k = 0; k < length * rounds; ++k, ++done) {
                    const float f = done < whole ? 1.0f : done == whole ? part : 0.0f; if (f <= 0.0f) return r;
                    constant float* at = first + \(stride) * (k % length); const bool isOwn = f < 1.0f && v[3] > 0.5f;
                    const SpaceTransform before = r; const SpaceWarpOp op = slot(isOwn ? v + 4 : at);
                    r = transformWarpOp(r, from, start, op, slot(at + 8));
                    // A group that adds its start keeps its own estimate, as in the app's shader.
                    if (adds && (op.type == 4 || op.type == 8)) { r.foldBend = before.foldBend; r.freeReach = before.freeReach; }
                    if (f < 1.0f && !isOwn) { r.point = mix(before.point, r.point, f); r.deScale = mix(before.deScale, r.deScale, f); r.curve = mix(before.curve, r.curve, f); }
                    if (adds && k % length == length - 1) { r.point += f * from; r.deScale += f * start; }
                }
                i += length;
            }
            return r;
        }
        }
        #undef WARP_HAS
        #undef WARP_HAS_CURVE
        #undef WARP_HAS_FOLD_BEND
        static float \(name)(float3 p, constant float* v) { const \(name)_file::SpaceTransform w = \(name)_file::carried(p, v + \(formula.values.count)); return \(name)_file::warpedDistance(\(formula.function)(w.point, v), w); }
        // Where the formula sees a point, and how much the space around it was stretched.
        static float4 \(name)_carried(float3 p, constant float* v) { const \(name)_file::SpaceTransform w = \(name)_file::carried(p, v + \(formula.values.count)); return float4(w.point, w.deScale); }
        \(formula.orbit.map { "static float3 \(name)_orbit(float3 p, constant float* v, int passes) { return \($0)(\(name)_carried(p, v).xyz, v, passes); }" } ?? "")
        """
    }

    /// The text from one line of a shader to another, without its comments and with every kind compiled in or out by its number.
    static func text(_ all: String, from: String, to: String) -> String {
        guard let a = all.range(of: from), let b = all.range(of: to, range: a.upperBound..<all.endIndex) else { assertionFailure("The shader has no \(from)"); return "" }
        return all[a.lowerBound..<b.lowerBound].split(separator: "\n").map { line in line.range(of: "//").map { line[..<$0.lowerBound] } ?? line }.joined(separator: "\n")
    }
    private static let functions: String = {
        let all = EmbeddedMetalSources.shadersMetal
        return (text(all, from: "FORCE_INLINE float3 warpAxisNorm(", to: "FORCE_INLINE int warpOpSlots(") + "\n" + text(all, from: "FORCE_INLINE float warpedDistance(", to: "FORCE_INLINE float warpedDivisor("))
            .replacingOccurrences(of: "is_function_constant_defined(FC_WARP_TYPE_MASK)", with: "false")
    }()
}

private extension SpaceWarpOpValue {
    static let identity: SpaceWarpOpValue = { var op = SpaceWarpOpValue(kind: .translate); op.axis = .zero; op.strength = 1; return op }()
}
