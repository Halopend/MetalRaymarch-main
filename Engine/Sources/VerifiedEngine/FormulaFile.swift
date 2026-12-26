import Foundation
import simd

/// A distance formula from a `.threshfx` file: its Metal source, and the controls that source declares.
public struct FormulaFile: Sendable, Identifiable {
    public struct Parameter: Sendable, Identifiable {
        public var index: Int, name: String, initial: Float, range: ClosedRange<Float>, step: Float
        public var isSwitch = false
        /// Named values, when it is a choice between a few.
        public var choices: [(name: String, value: Float)] = []
        public var id: Int { index }
    }
    public enum Problem: Error, LocalizedError {
        case format(String), kind(String), signature(Int), missing(String), forbidden(String), helper(String)
        public var errorDescription: String? {
            switch self {
            case .format(let why): "This is not a formula file: \(why)"
            case .kind(let kind): "This file holds a \(kind) effect. Only distance formulas can be a shape."
            case .signature(let n): "This formula uses signature \(n). The engine reads signature 1."
            case .missing(let name): "The source has no function named \(name)."
            case .forbidden(let word): "A formula may not contain \(word)."
            case .helper(let name): "This formula calls \(name), which was not given."
            }
        }
    }

    public var id: String, name: String, author: String?
    public var parameters: [Parameter]
    public var iterations: Int
    /// What the file asks of the app's marcher that this engine does not do.
    public var notes: [String]
    /// False for one that says its distance jumps.
    public var sharesRays: Bool
    /// The function a distance comes from, in the file's own source.
    let entry: String, source: String
    /// Whether the file also says what to colour by.
    let gathers: Bool

    /// - Parameter helpers: formulas this one may call. A file names the ones it needs, or, from before
    ///   files did that, simply calls them.
    public init(data: Data, helpers: [FormulaFile] = []) throws {
        /// Both versions of the format, and the same object inside a scene.
        struct Body: Decodable {
            struct Contract: Decodable { var version: Int?, dependencies: [String]? }
            struct Param: Decodable { var index: Int, name: String, `default`: Float, min: Float, max: Float, step: Float?, isBool: Bool?, isHidden: Bool? }
            var kind: String?, id: String, name: String, author: String?, source: String?, metalSource: String?
            var entry: String?, functionStem: String?, abi: Int?, shaderContract: Contract?, dependencies: [String]?
            var params: [Param]?, defaultIterations: Int?
        }
        struct File: Decodable { var threshfx: Int?, version: Int?, effect: Body?, formula: Body? }
        let body: Body
        do {
            let file = try JSONDecoder().decode(File.self, from: data)
            if let version = file.threshfx, version != 2 { throw Problem.format("it needs a newer version (\(version)).") }
            guard let found = file.effect ?? file.formula else { throw Problem.format("it has no effect in it.") }
            body = found
        } catch let error as DecodingError { throw Problem.format("\(error.localizedDescription)") }
        if let kind = body.kind, kind != "fractal" { throw Problem.kind(kind) }
        let signature = body.abi ?? body.shaderContract?.version ?? 1
        guard signature == 1 else { throw Problem.signature(signature) }
        guard let text = body.source ?? body.metalSource, let entry = body.entry ?? body.functionStem.map({ "DE_" + $0 }) else { throw Problem.format("it has no source.") }
        // The name goes into the program, so it has to be only a name.
        guard entry.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*/) != nil else { throw Problem.format("its function has no usable name.") }
        let code = text.replacing(/\/\/[^\n]*/, with: "")
        // A formula is a few functions. It may not read files while compiling, or add passes and buffers.
        for word in ["#include", "#import", "#pragma", "__has_include", "[[", "namespace", "??/"] where code.contains(word) { throw Problem.forbidden(word) }
        if let word = code.firstMatch(of: /\b(kernel|vertex|fragment)\b/) { throw Problem.forbidden(String(word.1)) }
        guard Self.defines(entry + "_Dist", in: text) else { throw Problem.missing(entry + "_Dist") }

        gathers = Self.defines(entry, in: text)
        id = body.id; name = body.name; author = body.author; self.entry = entry
        iterations = body.defaultIterations ?? 8
        var needed = helpers.filter { helper in helper.entry != entry && text.firstMatch(of: try! Regex("\\b\(helper.entry)(_Dist)?\\s*\\(")) != nil }
        for name in body.dependencies ?? body.shaderContract?.dependencies ?? [] {
            let wanted = "de_" + name.lowercased()
            guard let helper = helpers.first(where: { $0.entry.lowercased() == wanted }) else { throw Problem.helper(name) }
            if !needed.contains(where: { $0.entry == helper.entry }) { needed.append(helper) }
        }
        source = (needed.map(\.source) + [text]).joined(separator: "\n")
        notes = [("THRESHOLD_CUSTOM_RADIAL_REPEAT", "It jumps at the edge of every scale step, and asks the marcher to stop there. This engine does not, so holes are possible."),
                 ("THRESHOLD_CUSTOM_NORMAL_GRADIENT", "It brings its own shading direction. This engine measures the direction instead.")].filter { text.contains("#define " + $0.0) }.map(\.1)
        sharesRays = !text.contains("#define THRESHOLD_CUSTOM_RADIAL_REPEAT")
        let declared = Self.declared(in: text)
        parameters = body.params.map { list in
            list.filter { $0.isHidden != true }.compactMap { Self.parameter($0.index, $0.name, $0.default, $0.min, $0.max, $0.step, $0.isBool == true) }
        } ?? declared
    }

    public init(contentsOf url: URL, helpers: [FormulaFile] = []) throws { try self.init(data: Data(contentsOf: url), helpers: helpers) }

    private static func defines(_ name: String, in text: String) -> Bool { text.firstMatch(of: try! Regex("\\bfloat\\s+\(name)\\s*\\(")) != nil }

    private static func parameter(_ index: Int, _ name: String, _ initial: Float, _ low: Float, _ high: Float, _ step: Float?, _ isSwitch: Bool) -> Parameter? {
        guard (0..<16).contains(index), low < high, low.isFinite, high.isFinite, initial.isFinite else { return nil }
        return Parameter(index: index, name: name, initial: min(max(initial, low), high), range: low...high, step: step ?? 0, isSwitch: isSwitch)
    }

    /// `// @param 0 "Name" default=1 min=0 max=2 step=0.1 bool` and `// @choice 0 "Name" value=1`.
    private static func declared(in text: String) -> [Parameter] {
        var all: [Parameter] = []
        for line in text.split(separator: "\n") {
            guard let m = line.firstMatch(of: /^\s*\/\/\s*@(param|choice)\s+(\d+)\s+"((?:[^"\\]|\\.)+)"(.*)$/), let index = Int(m.2) else { continue }
            let name = String(m.3.replacing(/\\(.)/) { $0.1 }), words = m.4.split(separator: " ")
            func value(_ key: String) -> Float? { words.first { $0.hasPrefix(key + "=") }.flatMap { Float($0.dropFirst(key.count + 1)) } }
            if m.1 == "choice" {
                if let i = all.firstIndex(where: { $0.index == index }), let v = value("value") { all[i].choices.append((name, v)) }
            } else if !words.contains("hidden"), !all.contains(where: { $0.index == index }), let initial = value("default"), let low = value("min"), let high = value("max"),
                      let made = parameter(index, name, initial, low, high, value("step"), words.contains("bool")) { all.append(made) }
        }
        return all
    }

    /// A shape from this file. All of these are values: changing one never compiles.
    /// - Parameters:
    ///   - values: by parameter index. One left out takes its default.
    ///   - turn: applied on every pass of the formula's loop, for formulas that use it.
    ///   - container: the ball the shape is cut to. Many of these fractals go on forever.
    ///   - step: how much of the formula's distance to move. Below 1 is slower and misses less.
    public func formula(_ values: [Int: Float] = [:], iterations: Int? = nil, turn: simd_quatf? = nil, container: Float = 2, step: Float = 1) -> Formula {
        var slots = [Float](repeating: 0, count: 16)
        for p in parameters { slots[p.index] = values[p.index] ?? p.initial }
        for (index, value) in values where slots.indices.contains(index) { slots[index] = value }
        let m = simd_float3x3(turn ?? simd_quatf(angle: 0, axis: SIMD3(0, 1, 0)))
        // Named after its source, so two files never clash and the same file is compiled once.
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in (entry + source).utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        let name = "formula_" + String(hash, radix: 16)
        let macros = Set(source.matches(of: /(?m)^[ \t]*#[ \t]*define[ \t]+([A-Za-z_][A-Za-z0-9_]*)/).map { String($0.1) }).sorted()
        return Formula(function: name, source: """
        namespace \(name)_file {
        using namespace formula_support;
        \(source)
        }
        \(macros.map { "#undef \($0)" }.joined(separator: "\n"))
        static float \(name)(float3 p, constant float* v) {
            formula_support::FormulaParams fp;
            for (int i = 0; i < 16; ++i) fp.params[i] = v[i + 1];
            fp.rotMatrix1 = float3x3(float3(v[17], v[18], v[19]), float3(v[20], v[21], v[22]), float3(v[23], v[24], v[25]));
            fp.rotMatrix2 = float3x3(1.0f); fp.rotationFlags = v[26] > 0 ? 1u : 0u;
            return \(name)_file::\(entry)_Dist(p, fp, fp.rotMatrix1, int(v[0]));
        }
        \(gathers ? """
        static float3 \(name)_orbit(float3 p, constant float* v, int passes) {
            formula_support::FormulaParams fp; for (int i = 0; i < 16; ++i) fp.params[i] = v[i + 1];
            fp.rotMatrix1 = float3x3(float3(v[17], v[18], v[19]), float3(v[20], v[21], v[22]), float3(v[23], v[24], v[25]));
            fp.rotMatrix2 = float3x3(1.0f); fp.rotationFlags = v[26] > 0 ? 1u : 0u;
            formula_support::OrbitData o; o.trap = 1.0f; o.trapIteration = 0; o.trapPosition = o.finalP = float3(0); o.iterationsUsed = int(v[0]);
            \(name)_file::\(entry)(p, fp, fp.rotMatrix1, int(v[0]), passes, o);
            return float3(sqrt(saturate(o.trap)), float(o.trapIteration) / float(max(o.iterationsUsed, 1)), atan2(o.trapPosition.y, o.trapPosition.x) * 0.15915494f + 0.5f);
        }
        """ : "")
        """, values: [Float(iterations ?? self.iterations)] + slots + (0..<3).flatMap { [m[$0].x, m[$0].y, m[$0].z] } + [turn == nil ? 0 : 1],
        container: container, isCut: true, step: step, sharesRays: sharesRays, prelude: Self.support, orbit: gathers ? name + "_orbit" : nil)
    }

    /// What the format promises a formula: its parameters, and the helpers every formula could call.
    private static let support = """
    #ifndef FORCE_INLINE
    #define FORCE_INLINE static inline __attribute__((always_inline))
    #endif
    namespace formula_support {
    struct FormulaParams { float params[16]; float3x3 rotMatrix1, rotMatrix2; uint rotationFlags; };
    struct OrbitData { float trap; int trapIteration; float3 trapPosition, finalP; int iterationsUsed; float derivativeW = 1.0f; float3x3 jacobian = float3x3(1.0f); bool hasJacobian = false; };
    constant float kEpsLen = 1e-16f, kEpsAcos = 1e-8f, kLn2 = 0.6931471805599453f, kLog2_10 = 3.32192809488736234787f;
    FORCE_INLINE bool hasRot1Precomputed(FormulaParams fp) { return (fp.rotationFlags & 1u) != 0u; }
    FORCE_INLINE float3x3 rotationMatrix3(float3 v, float degrees) {
        float a = degrees * M_PI_F / 180.0f, c = cos(a), s = sin(a), t = 1.0f - c; v = normalize(v);
        return float3x3(float3(t*v.x*v.x + c, t*v.x*v.y - s*v.z, t*v.x*v.z + s*v.y), float3(t*v.x*v.y + s*v.z, t*v.y*v.y + c, t*v.y*v.z - s*v.x),
                        float3(t*v.x*v.z - s*v.y, t*v.y*v.z + s*v.x, t*v.z*v.z + c));
    }
    FORCE_INLINE float clamp11(float x) { return clamp(x, -1.0f, 1.0f); }
    FORCE_INLINE bool isIdentityRotation3(float3x3 m) {
        return all(abs(m[0] - float3(1, 0, 0)) <= 1e-6f) && all(abs(m[1] - float3(0, 1, 0)) <= 1e-6f) && all(abs(m[2] - float3(0, 0, 1)) <= 1e-6f);
    }
    FORCE_INLINE bool isFastIntegerPower(float p) {
        return p == 2.0f || p == 3.0f || p == 4.0f || p == 5.0f || p == 6.0f || p == 8.0f || p == 10.0f || p == 12.0f || p == 16.0f;
    }
    // r^p from r^2, by multiplying where the power allows.
    FORCE_INLINE float fastPowFromR2(float r2, float p) {
        float r4 = r2 * r2;
        if (p == 2.0f) return r2;
        if (p == 4.0f) return r4;
        if (p == 6.0f) return r4 * r2;
        if (p == 8.0f) return r4 * r4;
        if (p == 10.0f) return r4 * r4 * r2;
        if (p == 12.0f) return r4 * r4 * r4;
        if (p == 16.0f) { float r8 = r4 * r4; return r8 * r8; }
        return powr(max(r2, 1e-20f), 0.5f * p);
    }
    FORCE_INLINE float fastPowR(float r, float p) { return isFastIntegerPower(p) && p != 3.0f && p != 5.0f ? fastPowFromR2(r * r, p) : powr(max(r, 1e-10f), p); }
    FORCE_INLINE float2 unitComplexMul(float2 a, float2 b) { return float2(a.x * b.x - a.y * b.y, a.x * b.y + a.y * b.x); }
    FORCE_INLINE float2 unitComplexPow(float2 u, float p) {
        float2 u2 = unitComplexMul(u, u); if (p == 2.0f) return u2;
        if (p == 3.0f) return unitComplexMul(u2, u);
        float2 u4 = unitComplexMul(u2, u2); if (p == 4.0f) return u4;
        if (p == 5.0f) return unitComplexMul(u4, u);
        if (p == 6.0f) return unitComplexMul(u4, u2);
        float2 u8 = unitComplexMul(u4, u4); if (p == 8.0f) return u8;
        if (p == 10.0f) return unitComplexMul(u8, u2);
        if (p == 12.0f) return unitComplexMul(u8, u4);
        return unitComplexMul(u8, u8);
    }
    FORCE_INLINE float safePow(float a, float b) { return exp2(b * log2(max(a, 1e-30f))); }
    FORCE_INLINE float signedPow(float s, float e) { return sign(s) * exp2(e * log2(max(abs(s), 1e-30f))); }
    FORCE_INLINE void UpdateTrapMinR2(thread float& trap, thread int& trapIter, thread float3& trapPos, float r2, int i, int colorIterations, float3 p) {
        if (i < colorIterations && r2 < trap) { trap = r2; trapIter = i; trapPos = p; }
    }
    FORCE_INLINE float3 mapProjectToSphere(float3 p, float radius) { float l = dot(p, p); return l <= 1e-12f ? float3(radius, 0, 0) : p * (radius * rsqrt(l)); }
    }
    """
}
