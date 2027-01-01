import Foundation
@preconcurrency import Metal
import simd
import Testing
@testable import Threshold

@Suite("Primitive repeat")
struct PrimitiveRepeatTests {
    private static let repeatable = FractalPrimitiveKind.allCases.filter(\.canRepeat)

    private static func directions(_ count: Int, seed: UInt64 = 7) -> [SIMD3<Float>] {
        var generator = SplitMix(state: seed)
        return (0..<count).map { _ in
            var v: SIMD3<Float>
            repeat { v = SIMD3(.random(in: -1...1, using: &generator), .random(in: -1...1, using: &generator),
                               .random(in: -1...1, using: &generator)) }
            while simd_length(v) < 0.1 || simd_length(v) > 1
            return simd_normalize(v)
        }
    }

    /// Points spread evenly through a ball.
    private static func points(_ count: Int, within radius: Float, seed: UInt64) -> [SIMD3<Float>] {
        var generator = SplitMix(state: seed &* 31 &+ 17)
        return directions(count, seed: seed).map { $0 * (radius * cbrt(Float.random(in: 0.001...1, using: &generator))) }
    }

    private struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }

    private static func formula(_ kind: FractalPrimitiveKind, _ a: Float? = nil, _ b: Float? = nil) -> FormulaParams {
        var formula = kind.bundledFormulaParams
        if let a { FormulaCatalog.setParam(&formula, index: 1, value: a) }
        if let b { FormulaCatalog.setParam(&formula, index: 2, value: b) }
        return formula
    }

    // MARK: - Polytopes

    private static func reflection(_ n: SIMD3<Float>) -> simd_float3x3 {
        simd_float3x3(columns: (SIMD3(1, 0, 0) - 2 * n.x * n, SIMD3(0, 1, 0) - 2 * n.y * n, SIMD3(0, 0, 1) - 2 * n.z * n))
    }

    /// Every element of the group the mirrors generate, as matrices.
    private static func group(_ mirrors: [SIMD3<Float>]) -> [simd_float3x3] {
        func close(_ a: simd_float3x3, _ b: simd_float3x3) -> Bool {
            simd_distance(a.columns.0, b.columns.0) + simd_distance(a.columns.1, b.columns.1)
                + simd_distance(a.columns.2, b.columns.2) < 1e-3
        }
        var group = [matrix_identity_float3x3]
        var next = 0
        let generators = mirrors.map(reflection)
        while next < group.count {
            for mirror in generators {
                let g = mirror * group[next]
                if !group.contains(where: { close($0, g) }) { group.append(g) }
            }
            next += 1
        }
        return group
    }

    private static let everyFrame: [(polytope: RepeatPolytope, sides: Int)] =
        RepeatPolytope.allCases.filter { $0 != .polygon }.map { ($0, 6) } + PrimitiveRepeat.sidesRange.map { (.polygon, $0) }

    @Test("Corner, edge and face counts and edge lists are those of the named solids")
    func counts() {
        let expected: [RepeatPolytope: [Int]] = [
            .tetrahedron: [4, 6, 4], .cube: [8, 12, 6], .octahedron: [6, 12, 8],
            .dodecahedron: [20, 30, 12], .icosahedron: [12, 30, 20], .polygon: [6, 6, 2],
        ]
        for (polytope, counts) in expected {
            let frame = PolytopeFrame(polytope, sides: 6)
            #expect(RepeatPosition.allCases.map { frame.directions($0).count } == counts, "\(polytope)")
            #expect(frame.edges(corners: frame.directions(.corners)).count == counts[1], "\(polytope)")
        }
        for sides in PrimitiveRepeat.sidesRange {
            let frame = PolytopeFrame(.polygon, sides: sides)
            #expect(RepeatPosition.allCases.map { frame.directions($0).count } == [sides, sides, 2])
            #expect(frame.edges(corners: frame.directions(.corners)).count == sides)
        }
    }

    private static func xyz(_ v: SIMD4<Float>) -> SIMD3<Float> { SIMD3(v.x, v.y, v.z) }

    /// Rounds over the three walls that bring any point into the chamber: the
    /// long way there, which the shader took first (derivations, section 2).
    private static func wallPasses(_ polytope: RepeatPolytope, sides: Int) -> Int {
        switch polytope {
        case .tetrahedron, .cube, .octahedron: return 3
        case .dodecahedron, .icosahedron: return 5
        case .polygon: return (sides + 1) / 2
        }
    }

    private static func foldByWalls(_ start: SIMD3<Float>, _ polytope: RepeatPolytope, sides: Int) -> SIMD3<Float> {
        let mirrors = PolytopeFrame(polytope, sides: sides).mirrors
        var p = start
        for _ in 0..<wallPasses(polytope, sides: sides) {
            for n in mirrors { p -= 2 * min(simd_dot(p, n), 0) * n }
        }
        return p
    }

    /// Derivations, section 2.1: a point inside a chamber takes the same
    /// reflections as every other point of that chamber, so one point per
    /// group element settles the shader's fold for all of space.
    @Test("The shader's fold brings every chamber onto the first, for every polytope and polygon")
    func foldReachesTheChamber() async throws {
        let probe = try await Probe()
        let formula = FractalPrimitiveKind.sphere.bundledFormulaParams
        let orders: [RepeatPolytope: Int] = [.tetrahedron: 24, .cube: 48, .octahedron: 48, .dodecahedron: 120, .icosahedron: 120]
        for (polytope, sides) in Self.everyFrame {
            let frame = PolytopeFrame(polytope, sides: sides)
            let elements = Self.group(frame.mirrors)
            #expect(elements.count == orders[polytope] ?? 4 * sides, "\(polytope) \(sides)")
            // Inside the first chamber and off every mirror: a mix of its three rays.
            let home = simd_normalize(frame.points[0] * 0.5 + frame.points[1] * 0.3 + frame.points[2] * 0.2)
            #expect(frame.mirrors.allSatisfy { simd_dot(home, $0) > 0.02 }, "\(polytope) \(sides)")
            let recipe = PrimitiveRepeat(polytope: polytope, sides: sides)
            let uniforms = Probe.uniforms(formula, try #require(recipe.gpuRecord(for: formula)))
            // z of the pair: the fold read from the level, then the one all levels share.
            let folded = try probe.dispatch(probe.folds, elements.map { $0 * home }, uniforms: uniforms, as: simd_float2x4.self)
            for column in [\simd_float2x4.columns.0, \.columns.1] {
                let strays = folded.count { simd_distance(Self.xyz($0[keyPath: column]), home) > 1e-4 }
                #expect(strays == 0, "\(polytope) \(sides): \(strays) chambers are not folded home")
            }
            // Anywhere at all, chamber walls included, it is the point the walls alone lead to.
            let anywhere = Self.directions(2_000) + [SIMD3(1, 0, 0), SIMD3(0, -1, 0), SIMD3(0, 0, -1), SIMD3(-1, -1, 0), SIMD3(-1, 1, -1)]
            let there = try probe.dispatch(probe.folds, anywhere, uniforms: uniforms, as: simd_float2x4.self)
            #expect(zip(anywhere, there).allSatisfy {
                simd_distance(Self.xyz($1.columns.0), Self.foldByWalls($0, polytope, sides: sides)) < 2e-5
            }, "\(polytope) \(sides)")
        }
    }

    /// The scene fields say twice what the recipe holds: once in its records and
    /// once as switches a first compile can bake. Both draw the same.
    @Test("What a repeat promises about all its levels changes nothing")
    func traitsChangeNothing() async throws {
        let probe = try await Probe()
        let points = Self.points(3_000, within: 4, seed: 29)
        for preset in PrimitiveRepeatPreset.all {
            let formula = Self.formula(preset.primitive)
            let told = Probe.uniforms(formula, try #require(preset.recipe.gpuRecord(for: formula)))
            #expect(told.sceneFields.primitiveRepeatTraits != 0, "\(preset.id)")
            var untold = told
            untold.sceneFields.primitiveRepeatShape = 0
            untold.sceneFields.primitiveRepeatTraits = 0
            let a = try probe.dispatch(probe.repeated, points, uniforms: told, as: SIMD2<Float>.self)
            let b = try probe.dispatch(probe.repeated, points, uniforms: untold, as: SIMD2<Float>.self)
            #expect(zip(a, b).allSatisfy { abs($0.x - $1.x) < 1e-5 }, "\(preset.id)")
        }
        func traits(_ recipe: PrimitiveRepeat, _ kind: FractalPrimitiveKind) throws -> SceneFieldParams {
            let formula = Self.formula(kind)
            return packedSceneFields(primitives: [], repeatRecord: try #require(recipe.gpuRecord(for: formula)))
        }
        let plain = try traits(PrimitiveRepeat(), .torus)
        #expect(plain.primitiveRepeatShape == Int32(FractalPrimitiveKind.torus.selector) + 1)
        #expect(plain.primitiveRepeatTraits & 7 == kRepeatNoNested | kRepeatOnlyAdds | kRepeatNoBlend)
        // Each exception withdraws its own promise.
        let mixed = try traits(PrimitiveRepeat(levels: 3, rules: [
            RepeatLevelRule(), RepeatLevelRule(combine: .subtract, polytope: .tetrahedron, blend: 0.2, shape: RepeatLevelShape(.box)),
        ]), .sphere)
        #expect(mixed.primitiveRepeatShape == 0 && mixed.primitiveRepeatTraits == kRepeatNoNested)
        #expect(try traits(PrimitiveRepeat(isKepler: true), .sphere).primitiveRepeatTraits & kRepeatNoNested == 0)
    }

    // MARK: - Shader

    /// Distance and level at each point, from the shader the app draws with.
    private struct Probe {
        let device: MTLDevice, queue: MTLCommandQueue, library: MTLLibrary
        let repeated: MTLComputePipelineState, single: MTLComputePipelineState
        let sample: MTLComputePipelineState, legacy: MTLComputePipelineState, normals: MTLComputePipelineState
        let folds: MTLComputePipelineState

        init() async throws {
            let device = try #require(MTLCreateSystemDefaultDevice())
            self.device = device
            queue = try #require(device.makeCommandQueue())
            let source = try CustomShaderCompiler.synthesizeSource(fractal: nil, spaceWarp: nil, profile: .fragment) + """
            \n kernel void probeRepeat(constant Uniforms& u [[buffer(0)]], constant float3* points [[buffer(1)]],
                                       device float2* result [[buffer(2)]], uint id [[thread_position_in_grid]]) {
                FractalParams params = {};
                params.sceneFields = &u.sceneFields;
                OrbitCache cache;
                float d = MapUnified(points[id], params, 8, FractalTypeConstructionPrimitive, u.formulaParams);
                float tracked = MapWithOrbitCacheUnified(points[id], params, 8, FractalTypeConstructionPrimitive, u.formulaParams, 8, cache);
                result[id] = float2(d, abs(d - tracked) < 1e-5f ? (cache.trapIteration < 0 ? -1.0f : float(cache.trapIteration / 2)) : -99.0f);
            }
            kernel void probeSingle(constant Uniforms& u [[buffer(0)]], constant float3* points [[buffer(1)]],
                                    device float2* result [[buffer(2)]], uint id [[thread_position_in_grid]]) {
                result[id] = DE_ConstructionPrimitive_Dist(points[id], u.formulaParams, u.formulaParams.rotMatrix1, 8);
            }
            // The normal at a hit seen from 4 units away, where a probe steps 0.002.
            kernel void probeNormal(constant Uniforms& u [[buffer(0)]], constant float3* points [[buffer(1)]],
                                    device float4* result [[buffer(2)]], uint id [[thread_position_in_grid]]) {
                FractalParams params = {};
                params.sceneFields = &u.sceneFields;
                OrbitCache cache;
                MapWithOrbitCacheUnified(points[id], params, 8, FractalTypeConstructionPrimitive, u.formulaParams, 8, cache);
                result[id] = float4(GetNormal(points[id], 4.0f, params, 8, FractalTypeConstructionPrimitive, u.formulaParams, cache), 0.0f);
            }
            // The first level's fold, read from its record and from the code all levels share.
            kernel void probeFold(constant Uniforms& u [[buffer(0)]], constant float3* points [[buffer(1)]],
                                  device float2x4* result [[buffer(2)]], uint id [[thread_position_in_grid]]) {
                PrimitiveRepeatLevelGPU level = u.sceneFields.primitiveRepeats[0].levels[0];
                result[id][0] = float4(primitiveRepeatFold(points[id], level), 0.0f);
                level.mirror1.w = 0.0f;
                result[id][1] = float4(primitiveRepeatFold(points[id], level, u.sceneFields.primitiveRepeatTraits), 0.0f);
            }
            // The level that owns each point and its color, straight from the walk and as shading reads them.
            kernel void probeSample(constant Uniforms& u [[buffer(0)]], constant float3* points [[buffer(1)]],
                                    device float4* result [[buffer(2)]], uint id [[thread_position_in_grid]]) {
                FractalParams params = {};
                params.sceneFields = &u.sceneFields;
                OrbitCache cache;
                MapWithOrbitCacheUnified(points[id], params, 8, FractalTypeConstructionPrimitive, u.formulaParams, 8, cache);
                PrimitiveRepeatSample copy = primitiveRepeatDistance(points[id], u.sceneFields.primitiveRepeats, u.formulaParams, 8);
                result[id] = float4(float(copy.level), copy.colour, float(cache.trapIteration), float(cache.iterationsUsed));
            }

            // The walk as it was when every level shared one record, kept to show
            // that a recipe without rules still draws what it drew then.
            struct RepeatBeforeLevels { float4 mirror0, mirror1, mirror2, centre, step0, step1, step2; };
            FORCE_INLINE float3 foldBeforeLevels(float3 p, RepeatBeforeLevels r) {
                const int passes = int(r.step1.w);
                for (int i = 0; i < passes; ++i) {
                    p -= 2.0f * min(dot(p, r.mirror0.xyz), 0.0f) * r.mirror0.xyz;
                    p -= 2.0f * min(dot(p, r.mirror1.xyz), 0.0f) * r.mirror1.xyz;
                    p -= 2.0f * min(dot(p, r.mirror2.xyz), 0.0f) * r.mirror2.xyz;
                }
                return p;
            }
            FORCE_INLINE float2 distanceBeforeLevels(float3 p, RepeatBeforeLevels r, FormulaParams fp, int iterations) {
                const float size = r.mirror0.w;
                const float levels = r.mirror1.w;
                const int first = int(r.mirror2.w);
                const int last = min(int(ceil(levels)), 8);
                const float3x3 step = float3x3(r.step0.xyz, r.step1.xyz, r.step2.xyz);
                float best = kRayMissThreshold * 4.0f;
                int bestLevel = first;
                float3 q = p;
                float scale = 1.0f;
                for (int level = 0; level <= last; ++level) {
                    const float band = r.centre.w * scale;
                    if (level > 0) {
                        if ((length(q) - r.step0.w) * scale >= best + band) break;
                        q = step * (foldBeforeLevels(q, r) - r.centre.xyz);
                        scale *= size;
                    }
                    const float grown = saturate(levels - float(level) + 1.0f);
                    if (level < first || grown <= 0.0f) continue;
                    float d = DE_ConstructionPrimitive_Dist(q / grown, fp, fp.rotMatrix1, iterations) * grown * scale;
                    const float width = r.centre.w * scale;
                    float blended = min(best, d);
                    if (width > 0.0f) {
                        float h = max(width - abs(best - d), 0.0f) / width;
                        blended -= h * h * width * 0.25f;
                    }
                    if (d < best) { bestLevel = level; }
                    best = blended;
                }
                return float2(best, float(bestLevel));
            }
            kernel void probeBeforeLevels(constant Uniforms& u [[buffer(0)]], constant float3* points [[buffer(1)]],
                                          device float4* result [[buffer(2)]], constant RepeatBeforeLevels& before [[buffer(3)]],
                                          uint id [[thread_position_in_grid]]) {
                PrimitiveRepeatSample now = primitiveRepeatDistance(points[id], u.sceneFields.primitiveRepeats, u.formulaParams, 8);
                float2 then = distanceBeforeLevels(points[id], before, u.formulaParams, 8);
                result[id] = float4(now.distance, float(now.level), then.x, then.y);
            }
            """
            let library = try await device.makeLibrary(source: source, options: nil)
            self.library = library
            func pipeline(_ name: String) async throws -> MTLComputePipelineState {
                try await device.buildPipeline(
                    function: library.makeFunction(name: name, constantValues: .scene(warpOps: [], type: .constructionPrimitive)))
            }
            repeated = try await pipeline("probeRepeat")
            single = try await pipeline("probeSingle")
            sample = try await pipeline("probeSample")
            legacy = try await pipeline("probeBeforeLevels")
            normals = try await pipeline("probeNormal")
            folds = try await pipeline("probeFold")
        }

        static func uniforms(_ formula: FormulaParams, _ record: PrimitiveRepeatGPU?) -> Uniforms {
            var uniforms = Uniforms()
            uniforms.formulaParams = formula
            uniforms.sceneFields = packedSceneFields(primitives: [], repeatRecord: record)
            return uniforms
        }

        /// `probeRepeat` with every word of the scene fields compiled in as a
        /// literal, the way a settled scene's pipeline has them.
        func baked(_ uniforms: Uniforms) async throws -> MTLComputePipelineState {
            let start = try #require(MemoryLayout<Uniforms>.offset(of: \.sceneFields)) / 4
            let fields = start..<(start + MemoryLayout<SceneFieldParams>.size / 4)
            let constants = MTLFunctionConstantValues.scene(warpOps: [], type: .constructionPrimitive)
            ShaderParameterLayout.apply(ShaderParameterLayout.capture(uniforms).enumerated().map {
                fields.contains($0.offset) ? $0.element : nil
            }, to: constants)
            return try await device.buildPipeline(
                function: library.makeFunction(name: "probeRepeat", constantValues: constants))
        }

        func dispatch<Out>(_ pipeline: MTLComputePipelineState, _ points: [SIMD3<Float>], uniforms: Uniforms,
                           extra: [SIMD4<Float>] = [], as: Out.Type) throws -> [Out] {
            var uniforms = uniforms
            let input = try #require(device.makeBuffer(bytes: points, length: points.count * 16))
            let output = try #require(device.makeBuffer(length: points.count * MemoryLayout<Out>.stride))
            let block = try #require(device.makeBuffer(bytes: &uniforms, length: MemoryLayout<Uniforms>.stride))
            var buffers = [block, input, output]
            if !extra.isEmpty { buffers.append(try #require(device.makeBuffer(bytes: extra, length: extra.count * 16))) }
            let commands = try #require(queue.makeCommandBuffer())
            let encoder = try #require(commands.makeComputeCommandEncoder())
            encoder.setComputePipelineState(pipeline)
            for (index, buffer) in buffers.enumerated() { encoder.setBuffer(buffer, offset: 0, index: index) }
            encoder.dispatchThreads(MTLSize(width: points.count, height: 1, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
            encoder.endEncoding()
            commands.commit()
            commands.waitUntilCompleted()
            #expect(commands.status == .completed)
            return Array(UnsafeBufferPointer(start: output.contents().assumingMemoryBound(to: Out.self),
                                             count: points.count))
        }

        func run(_ pipeline: MTLComputePipelineState, _ points: [SIMD3<Float>], formula: FormulaParams,
                 record: PrimitiveRepeatGPU? = nil) throws -> [SIMD2<Float>] {
            try dispatch(pipeline, points, uniforms: Self.uniforms(formula, record), as: SIMD2<Float>.self)
        }

        /// The repeat's distance at each point.
        func distances(_ recipe: PrimitiveRepeat, _ formula: FormulaParams, _ points: [SIMD3<Float>]) throws -> [Float] {
            try run(repeated, points, formula: formula, record: #require(recipe.gpuRecord(for: formula))).map(\.x)
        }
    }

    private static func hollow(_ formula: FormulaParams, thickness: Float) -> FormulaParams {
        var formula = formula
        FormulaCatalog.setParam(&formula, index: FractalPrimitiveKind.hollowIndex, value: 1)
        FormulaCatalog.setParam(&formula, index: FractalPrimitiveKind.shellThicknessIndex, value: thickness)
        return formula
    }

    @Test("Hollow leaves a wall of the set thickness, alone and repeated")
    func hollowShell() async throws {
        let probe = try await Probe()
        let points = Self.points(2_000, within: 2.5, seed: 41)
        for kind in FractalPrimitiveKind.allCases {
            let solid = kind.bundledFormulaParams
            let record = kind.canRepeat ? PrimitiveRepeat(levels: 3).gpuRecord(for: solid) : nil
            for record in kind.canRepeat ? [nil, record] : [nil] {
                let before = try probe.run(probe.repeated, points, formula: solid, record: record)
                let after = try probe.run(probe.repeated, points, formula: Self.hollow(solid, thickness: 0.06), record: record)
                let worst = zip(before, after).map { b, a in
                    abs(a.x - (kind.canBeHollow ? abs(b.x) - 0.03 : b.x))
                }.max() ?? .infinity
                #expect(worst < 1e-5, "\(kind) repeated: \(record != nil), off by \(worst)")
                // -99 marks a point where the shading path measured something else.
                #expect(!after.contains { $0.y == -99 }, "\(kind) shades a different surface")
            }
        }
    }

    @Test("A paper-thin wall faces outward outside and inward inside")
    func hollowNormals() async throws {
        let probe = try await Probe()
        let directions = Self.directions(500, seed: 43)
        for thickness: Float in [0, 0.0002, 0.05] {
            let formula = Self.hollow(Self.formula(.sphere, 1), thickness: thickness)
            for side: Float in [1, -1] {
                let points = directions.map { $0 * (1 + side * (0.5 * thickness + 1e-4)) }
                let normals = try probe.dispatch(probe.normals, points, uniforms: Probe.uniforms(formula, nil),
                                                 as: SIMD4<Float>.self)
                let worst = zip(directions, normals).map { simd_dot($0 * side, $1.xyz3) }.min() ?? -1
                #expect(worst > 0.99, "thickness \(thickness), side \(side): \(worst)")
            }
        }
    }

    /// Every copy's centre, scale and level, placed one at a time.
    private static func copies(_ r: PrimitiveRepeat, _ record: PrimitiveRepeatGPU, levels: Int)
        -> [(centre: SIMD3<Float>, scale: Float, level: Int)] {
        let group = Self.group(PolytopeFrame(r).mirrors)
        let first = record[level: 0]
        let grow = simd_float3x3(first.step0.xyz3, first.step1.xyz3, first.step2.xyz3).inverse
        var round: [(simd_float3x3, SIMD3<Float>)] = [(matrix_identity_float3x3, .zero)]
        var all: [(centre: SIMD3<Float>, scale: Float, level: Int)] = [(.zero, 1, 0)]
        for level in 1...levels {
            var following: [(simd_float3x3, SIMD3<Float>)] = []
            for (basis, origin) in round {
                for g in group {
                    let centre = origin + basis * (g * first.centre.xyz3)
                    // Balls look the same however they are turned, but their own copies do not.
                    following.append((basis * g * grow, centre))
                }
            }
            let scale = powf(r.size, Float(level))
            all += following.map { ($0.1, scale, level) }
            round = following
        }
        return all
    }

    @Test("One level of balls is exactly the nearest of all balls, for every polytope and position")
    func firstLevelMatchesPlacingEveryCopy() async throws {
        let probe = try await Probe()
        let formula = FractalPrimitiveKind.sphere.bundledFormulaParams
        let points = zip(Self.directions(600), 0...).map { $0 * (0.3 + Float($1 % 40) * 0.08) }
        for polytope in RepeatPolytope.allCases {
            for position in RepeatPosition.allCases {
                for sides in polytope == .polygon ? Array(PrimitiveRepeat.sidesRange) : [6] {
                    let r = PrimitiveRepeat(polytope: polytope, sides: sides, position: position, size: 0.4, levels: 1)
                    let record = try #require(r.gpuRecord(for: formula))
                    // Many group elements put a ball in the same place.
                    let sites = PolytopeFrame(r).directions(position).map { $0 * simd_length(record[level: 0].centre.xyz3) }
                    let balls = [(SIMD3<Float>.zero, Float(1))] + sites.map { ($0, r.size) }
                    let got = try probe.run(probe.repeated, points, formula: formula, record: record)
                    let wrong = zip(points, got).filter { p, value in
                        abs(value.x - balls.map { simd_distance(p, $0.0) - $0.1 }.min()!) >= 2e-3
                    }
                    #expect(wrong.isEmpty, "\(polytope) \(sides) \(position)")
                }
            }
        }
    }

    @Test("Deeper levels, turned and tilted: every distance belongs to a real copy and the march cannot overstep")
    func deeperLevels() async throws {
        let probe = try await Probe()
        let formula = FractalPrimitiveKind.sphere.bundledFormulaParams
        let points = zip(Self.directions(250), 0...).map { $0 * (0.5 + Float($1 % 30) * 0.1) }
        let recipes = [
            PrimitiveRepeat(levels: 2),
            PrimitiveRepeat(size: 0.55, gap: -0.15, turn: 35, tilt: 28, levels: 2),
            PrimitiveRepeat(polytope: .tetrahedron, position: .corners, size: 0.5, turn: 20, levels: 2),
            PrimitiveRepeat(polytope: .polygon, sides: 5, position: .edges, size: 0.4, tilt: -40, levels: 3),
        ]
        for r in recipes {
            let record = try #require(r.gpuRecord(for: formula))
            let balls = Self.copies(r, record, levels: Int(r.levels))
            let got = try probe.run(probe.repeated, points, formula: formula, record: record)
            for (p, value) in zip(points, got) {
                let distances = balls.map { simd_distance(p, $0.centre) - $0.scale }
                #expect(value.x >= distances.min()! - 2e-3)
                #expect(distances.contains { abs($0 - value.x) < 3e-3 }, "\(r.polytope) at \(p): no copy at \(value.x)")
            }
            // 1-Lipschitz: a step of length s never changes the field by more than s.
            let moved = zip(points, Self.directions(points.count, seed: 99)).map { $0 + 0.05 * $1 }
            let after = try probe.run(probe.repeated, moved, formula: formula, record: record)
            for (a, b) in zip(got, after) { #expect(abs(a.x - b.x) <= 0.05 + 1e-3) }
        }
    }

    @Test("Skipping levels that are out of reach changes nothing")
    func earlyOutIsExact() async throws {
        let probe = try await Probe()
        // The walk only looks for a stop before shapes that are costly to measure.
        let formula = FractalPrimitiveKind.torus.bundledFormulaParams
        let ball = FractalPrimitiveKind.sphere.bundledFormulaParams
        #expect(try #require(PrimitiveRepeat().gpuRecord(for: formula))[level: 0].extra.w > 0)
        #expect(try #require(PrimitiveRepeat().gpuRecord(for: ball))[level: 0].extra.w == 0)
        let points = zip(Self.directions(1_000), 0...).map { $0 * (0.2 + Float($1 % 60) * 0.1) }
        for r in [PrimitiveRepeat(), PrimitiveRepeat(size: 0.6, gap: 0.3, turn: 50, tilt: 30, levels: 6.4, blend: 0.3),
                  PrimitiveRepeat(polytope: .icosahedron, position: .corners, size: 0.3, levels: 4)] {
            let record = try #require(r.gpuRecord(for: formula))
            var everything = record
            for level in 0..<PrimitiveRepeat.maximumLevels { everything[level: level].step0.w = 1e6 }
            let quick = try probe.run(probe.repeated, points, formula: formula, record: record)
            let full = try probe.run(probe.repeated, points, formula: formula, record: everything)
            #expect(zip(quick, full).allSatisfy { abs($0.x - $1.x) < 1e-5 && $0.y == $1.y })
        }
    }

    private static let dimensionSets: [(Float, Float)?] = [nil, (0.7, 0.3), (0.4, 1.3)]

    @Test("Contact distances and reach agree with every shape the shader draws")
    func extents() async throws {
        let probe = try await Probe()
        let withHoles: Set<FractalPrimitiveKind> = [.torus, .boxFrame, .link]
        let u = Self.directions(400)
        for kind in Self.repeatable {
            for dimensions in Self.dimensionSets {
                let formula = Self.formula(kind, dimensions?.0, dimensions?.1)
                let a = FormulaCatalog.getParam(formula, index: 1), b = FormulaCatalog.getParam(formula, index: 2)
                let extents = u.map { kind.contactExtent(along: $0, a, b) }
                let reach = kind.boundingRadius(a, b)
                let outside = try probe.run(probe.single, u.map { $0 * (reach * 1.001) }, formula: formula)
                #expect(outside.allSatisfy { $0.x > -1e-4 }, "\(kind) \(a) \(b) is wider than its reach")
                let beyond = try probe.run(probe.single, zip(u, extents).map { $0 * ($1 + 0.02) }, formula: formula)
                #expect(beyond.allSatisfy { $0.x > 0 }, "\(kind) \(a) \(b) continues past its contact distance")
                if !withHoles.contains(kind) {
                    let within = try probe.run(probe.single, zip(u, extents).map { $0 * ($1 - 0.02) }, formula: formula)
                    #expect(within.allSatisfy { $0.x < 0 }, "\(kind) \(a) \(b) stops short of its contact distance")
                    let surface = try probe.run(probe.single, zip(u, extents).map { $0 * $1 }, formula: formula)
                    #expect(surface.allSatisfy { abs($0.x) < 2e-3 }, "\(kind) \(a) \(b) contact is off the surface")
                }
            }
        }
    }

    @Test("Past its bounding ball, every shape measures at least its far-field share of the way to the ball")
    func farField() async throws {
        let probe = try await Probe()
        let u = Self.directions(900, seed: 21)
        for kind in Self.repeatable {
            for dimensions in Self.dimensionSets {
                let formula = Self.formula(kind, dimensions?.0, dimensions?.1)
                let a = FormulaCatalog.getParam(formula, index: 1), b = FormulaCatalog.getParam(formula, index: 2)
                let reach = kind.boundingRadius(a, b), share = kind.farFieldFactor(a, b)
                #expect(share > 0 && share <= 1, "\(kind) \(a) \(b)")
                #expect((share == 1) == kind.isExactOutside, "\(kind) \(a) \(b)")
                // From the ball itself out to about 25 times its radius.
                let points = zip(u, 0...).map { $0 * (reach * (1 + Float($1 % 60) * 0.4)) }
                let values = try probe.run(probe.single, points, formula: formula)
                let short = zip(points, values).filter { p, value in
                    value.x < share * (simd_length(p) - reach) - 1e-4 * (1 + simd_length(p))
                }
                #expect(short.isEmpty, "\(kind) \(a) \(b): \(short.count) values fall below the share \(share)")
            }
        }
        for kind in FractalPrimitiveKind.allCases where !kind.canRepeat {
            #expect(kind.farFieldFactor(1, 1) == 0 && !kind.isExactOutside)
        }
    }

    @Test("Each shape's mirrors are those of the shader's field, and no others among the candidates")
    func mirrors() async throws {
        let probe = try await Probe()
        var candidates: [SIMD3<Float>] = [SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)]
        for (i, j) in [(0, 1), (1, 2), (0, 2)] {
            for sign: Float in [1, -1] {
                var n = SIMD3<Float>.zero
                n[i] = 1
                n[j] = sign
                candidates.append(simd_normalize(n))
            }
        }
        // The 15 icosahedral mirrors: the frame's three, reflected in each other until nothing new appears.
        var icosahedral = PolytopeFrame(.icosahedron, sides: 5).mirrors
        var next = 0
        while next < icosahedral.count {
            for mirror in icosahedral.prefix(3) {
                let image = icosahedral[next] - 2 * simd_dot(icosahedral[next], mirror) * mirror
                if !icosahedral.contains(where: { simd_length(simd_cross($0, image)) < 1e-3 }) { icosahedral.append(image) }
            }
            next += 1
        }
        #expect(icosahedral.count == 15)
        candidates += icosahedral
        // Upright planes every 30 degrees and one between, a mirror of the
        // icosahedron turned a quarter of the way round, and tilted planes.
        candidates += (0..<6).map { SIMD3(cos(Float($0) * .pi / 6), 0, sin(Float($0) * .pi / 6)) }
        candidates += [SIMD3(cos(0.7), 0, sin(0.7)), SIMD3(0.309017, 0.809017, 0.5),
                       simd_normalize(SIMD3(1, 1, 1)), simd_normalize(SIMD3(1, 2, 3))]

        let points = Self.points(300, within: 2.4, seed: 5)
        let mirrored = candidates.flatMap { n in points.map { $0 - 2 * simd_dot($0, n) * n } }
        for kind in Self.repeatable {
            for dimensions in Self.dimensionSets {
                let formula = Self.formula(kind, dimensions?.0, dimensions?.1)
                let values = try probe.run(probe.single, points + mirrored, formula: formula).map(\.x)
                for (index, n) in candidates.enumerated() {
                    let change = points.indices.map { abs(values[$0] - values[(index + 1) * points.count + $0]) }.max()!
                    if kind.isMirror(n) {
                        #expect(change < 1e-4, "\(kind): the plane with normal \(n) is no mirror, the field changes by \(change)")
                        #expect(kind.isMirror(-n * 3))
                    } else if dimensions == nil {
                        // At the bundled dimensions no shape is more regular than its kind.
                        #expect(change > 1e-3, "\(kind): the plane with normal \(n) is a mirror the kind does not claim")
                    }
                }
            }
        }
        for kind in FractalPrimitiveKind.allCases where !kind.canRepeat {
            #expect(!kind.isMirror(SIMD3(1, 0, 0)))
        }
        #expect(!FractalPrimitiveKind.sphere.isMirror(.zero))
    }

    // MARK: - Pyramid

    private static func closestOnTriangle(_ p: SIMD3<Float>, _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) -> SIMD3<Float> {
        let ab = b - a, ac = c - a, ap = p - a
        let d1 = simd_dot(ab, ap), d2 = simd_dot(ac, ap)
        if d1 <= 0 && d2 <= 0 { return a }
        let bp = p - b
        let d3 = simd_dot(ab, bp), d4 = simd_dot(ac, bp)
        if d3 >= 0 && d4 <= d3 { return b }
        let vc = d1 * d4 - d3 * d2
        if vc <= 0 && d1 >= 0 && d3 <= 0 { return a + ab * (d1 / (d1 - d3)) }
        let cp = p - c
        let d5 = simd_dot(ab, cp), d6 = simd_dot(ac, cp)
        if d6 >= 0 && d5 <= d6 { return c }
        let vb = d5 * d2 - d1 * d6
        if vb <= 0 && d2 >= 0 && d6 <= 0 { return a + ac * (d2 / (d2 - d6)) }
        let va = d3 * d6 - d5 * d4
        if va <= 0 && d4 - d3 >= 0 && d5 - d6 >= 0 { return b + (c - b) * ((d4 - d3) / ((d4 - d3) + (d5 - d6))) }
        let scale = 1 / (va + vb + vc)
        return a + ab * (vb * scale) + ac * (vc * scale)
    }

    /// The pyramid's five faces as triangles: height `a`, base half width `b`, centred.
    private static func pyramidFaces(_ a: Float, _ b: Float) -> [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] {
        let apex = SIMD3<Float>(0, a / 2, 0)
        let base = [SIMD3(b, -a / 2, b), SIMD3(-b, -a / 2, b), SIMD3(-b, -a / 2, -b), SIMD3(b, -a / 2, -b)]
        return (0..<4).map { (apex, base[$0], base[($0 + 1) % 4]) } + [(base[0], base[1], base[2]), (base[0], base[2], base[3])]
    }

    /// The true distance to the solid pyramid, negative inside, from its faces one by one.
    private static func pyramidDistance(_ p: SIMD3<Float>, _ a: Float, _ b: Float) -> Float {
        let toSurface = pyramidFaces(a, b).map { simd_distance(p, closestOnTriangle(p, $0.0, $0.1, $0.2)) }.min()!
        let slant = (a * a + b * b).squareRoot()
        let sides = [p.x, -p.x, p.z, -p.z].map { (a * $0 + b * p.y - 0.5 * a * b) / slant }
        return max(sides.max()!, -p.y - a / 2) <= 0 ? -toSurface : toSurface
    }

    @Test("The pyramid's value never passes its true distance on either side, and is zero on its surface")
    func pyramid() async throws {
        let probe = try await Probe()
        for (a, b): (Float, Float) in [(1.6, 0.9), (0.7, 0.3), (0.4, 1.3), (3, 0.5)] {
            let formula = Self.formula(.pyramid, a, b)
            let reach = FractalPrimitiveKind.pyramid.boundingRadius(a, b)
            // Most points close enough for a fair share to fall inside.
            let points = Self.points(2_200, within: reach * 1.1, seed: 11) + Self.points(800, within: reach * 3, seed: 14)
            let truth = points.map { Self.pyramidDistance($0, a, b) }
            let values = try probe.run(probe.single, points, formula: formula).map(\.x)
            let tolerance = 2e-5 * (1 + reach)
            #expect(truth.count { $0 < 0 } > 20, "\(a) \(b): the sample has too few points inside")
            #expect(zip(values, truth).allSatisfy { value, distance in
                // Never beyond the surface, and on the same side of it.
                abs(value) <= abs(distance) + tolerance && (abs(distance) < tolerance || (value < 0) == (distance < 0))
            }, "\(a) \(b)")

            let steps = Self.directions(points.count, seed: 12)
            let moved = zip(points, zip(steps, 0...)).map { $0 + $1.0 * (reach * [0.001, 0.02, 0.3][$1.1 % 3]) }
            let after = try probe.run(probe.single, moved, formula: formula).map(\.x)
            #expect(points.indices.allSatisfy {
                abs(values[$0] - after[$0]) <= simd_distance(points[$0], moved[$0]) * (1 + 1e-3) + 1e-5
            }, "\(a) \(b) is not 1-Lipschitz")

            var surface: [SIMD3<Float>] = []
            for face in Self.pyramidFaces(a, b) {
                for u in stride(from: Float(0), through: 1, by: 0.125) {
                    for v in stride(from: Float(0), through: 1 - u, by: 0.125) {
                        surface.append(face.0 + (face.1 - face.0) * u + (face.2 - face.0) * v)
                    }
                }
            }
            let onSurface = try probe.run(probe.single, surface, formula: formula).map(\.x)
            #expect(onSurface.allSatisfy { abs($0) < tolerance }, "\(a) \(b) is not zero on its surface")
        }

        // The earlier field returned 0.789 and 0.528 here, 0.01 under the base
        // of the bundled pyramid, and -0.784 on the base itself.
        let bundled = FractalPrimitiveKind.pyramid.bundledFormulaParams
        let under = try probe.run(probe.single, [SIMD3(0, -0.81, 0), SIMD3(0.3, -0.81, 0.2), SIMD3(0, -0.8, 0), SIMD3(0, -0.79, 0)],
                                  formula: bundled).map(\.x)
        #expect(zip(under, [0.01, 0.01, 0, -0.01]).allSatisfy { abs($0 - $1) < 1e-5 }, "\(under)")
    }

    // MARK: - Exactness

    /// One copy: a point `y` of its own space sits at `centre + scale * basis * y`.
    private struct Placed {
        var basis: simd_float3x3
        var scale: Float
        var centre: SIMD3<Float>
    }

    /// Every copy of every walked level, placed one at a time; entry 0 is the
    /// parent alone. `everyElement` places a copy for each element of the
    /// level's group, otherwise one for each place a copy can sit.
    private static func placements(_ plan: ResolvedRepeat, everyElement: Bool) -> [[Placed]] {
        var rounds = [[Placed(basis: matrix_identity_float3x3, scale: 1, centre: .zero)]]
        for level in plan.levels {
            var elements = group(level.frame.mirrors)
            if !everyElement {
                var sites: [SIMD3<Float>] = []
                elements = elements.filter { g in
                    let site = g * level.centre
                    if sites.contains(where: { simd_distance($0, site) < 1e-3 * level.distance }) { return false }
                    sites.append(site)
                    return true
                }
            }
            // The shader enters a copy with turn * (p - centre) / size.
            let out = simd_float3x3(level.rotation).transpose
            var next: [Placed] = []
            for parent in rounds[rounds.count - 1] {
                for g in elements {
                    next.append(Placed(basis: parent.basis * g * out, scale: parent.scale * level.ratio,
                                       centre: parent.centre + parent.scale * (parent.basis * (g * level.centre))))
                }
            }
            rounds.append(next)
        }
        return rounds
    }

    /// True distances, written out here and not taken from the shader.
    private static func exactDistance(_ shape: RepeatLevelShape, _ p: SIMD3<Float>) -> Float {
        let a = max(shape.a, 0.001), b = max(shape.b, 0)
        switch shape.kind {
        case .sphere, .mandelboxSeed:
            return simd_length(p) - a
        case .box:
            let round = min(b, a)
            let q = simd_abs(p) - SIMD3(repeating: a - round)
            return simd_length(simd_max(q, .zero)) + min(q.max(), 0) - round
        case .capsule:
            return simd_length(SIMD3(p.x, p.y - min(max(p.y, -a), a), p.z)) - max(b, 0.001)
        case .cylinder:
            let d = SIMD2(simd_length(SIMD2(p.x, p.z)) - max(b, 0.001), abs(p.y) - a)
            return min(d.max(), 0) + simd_length(simd_max(d, .zero))
        case .torus:
            return simd_length(SIMD2(simd_length(SIMD2(p.x, p.z)) - a, p.y)) - max(b, 0.001)
        default:
            fatalError("no reference distance for \(shape.kind)")
        }
    }

    /// The distance to the nearest drawn copy, each measured on its own.
    private static func nearestCopy(_ plan: ResolvedRepeat, everyElement: Bool, _ points: [SIMD3<Float>]) -> [Float] {
        let rounds = placements(plan, everyElement: everyElement)
        var balls: [SIMD4<Float>] = []
        var seen = Set<SIMD4<Int32>>()
        var solids: [(shape: RepeatLevelShape, turn: simd_float3x3, scale: Float, centre: SIMD3<Float>)] = []
        func add(_ shape: RepeatLevelShape, _ copy: Placed, grown: Float) {
            let scale = copy.scale * grown
            guard shape.kind == .sphere else {
                solids.append((shape, copy.basis.transpose, scale, copy.centre))
                return
            }
            // Many elements put a ball in the same place.
            let ball = SIMD4(copy.centre, scale * shape.a)
            if seen.insert(SIMD4<Int32>((ball * 2e4).rounded(.toNearestOrEven))).inserted { balls.append(ball) }
        }
        if plan.parentIsDrawn { add(plan.parentShape, rounds[0][0], grown: 1) }
        // The newest level is part grown about each copy's own centre.
        let newest = min(max(plan.walkedLevels - Float(plan.levels.count) + 1, 0), 1)
        for (index, level) in plan.levels.enumerated() where level.isDrawn {
            for copy in rounds[index + 1] { add(level.shape, copy, grown: index == plan.levels.count - 1 ? newest : 1) }
        }
        return points.map { p in
            var best = Float.infinity
            for ball in balls { best = min(best, simd_distance(p, SIMD3(ball.x, ball.y, ball.z)) - ball.w) }
            for solid in solids {
                best = min(best, solid.scale * exactDistance(solid.shape, solid.turn * (p - solid.centre) / solid.scale))
            }
            return best
        }
    }

    /// A recipe labelled exact, checked against every copy placed one by one.
    private func expectExact(_ probe: Probe, _ name: String, _ recipe: PrimitiveRepeat, _ formula: FormulaParams,
                             everyElement: Bool, points count: Int = 1_500) throws {
        #expect(recipe.exactness(for: formula) == .exact, "\(name) is labelled \(recipe.exactness(for: formula))")
        let plan = try #require(recipe.resolved(for: formula))
        let extent = max(plan.parentShape.kind.boundingRadius(plan.parentShape.a, plan.parentShape.b),
                         plan.levels.first?.tailReach ?? 0)
        let points = Self.points(count, within: extent * 1.5, seed: UInt64(name.utf8.reduce(0) { $0 &* 131 &+ Int($1) } & 0xffff))
        let truth = Self.nearestCopy(plan, everyElement: everyElement, points)
        let got = try probe.distances(recipe, formula, points)
        var outside = 0
        var worst: Float = 0
        for (value, distance) in zip(got, truth) where distance > 1e-3 {
            outside += 1
            worst = max(worst, abs(value - distance))
        }
        #expect(outside > count / 4, "\(name): only \(outside) points are outside the shape")
        #expect(worst < 2e-4, "\(name): off by \(worst) from the nearest copy")
    }

    @Test("A recipe labelled exact measures the true distance to every copy placed one by one")
    func exactLabelIsTruthful() async throws {
        let probe = try await Probe()
        let sphere = Self.formula(.sphere)

        // Balls on every polytope and position, two levels, at the largest size that clears.
        for (polytope, sides) in Self.everyFrame where polytope != .polygon || [3, 5, 6, 8].contains(sides) {
            for position in RepeatPosition.allCases {
                let fits = [Float(0.45), 0.3, 0.2, 0.12, 0.07]
                    .map { PrimitiveRepeat(polytope: polytope, sides: sides, position: position, size: $0, levels: 2) }
                    .first { $0.exactness(for: sphere) == .exact }
                let recipe = try #require(fits, "\(polytope) \(sides) \(position) is exact at no size")
                try expectExact(probe, "balls \(polytope) \(sides) \(position) \(recipe.size)", recipe, sphere,
                                everyElement: true, points: 1_000)
            }
        }

        // Rounded boxes keep every mirror of the cube, so each copy is placed
        // once for every element of the group and all 48 coincide.
        let box = Self.formula(.box, 1, 0.2)
        for position in RepeatPosition.allCases {
            try expectExact(probe, "boxes \(position)", PrimitiveRepeat(position: position, size: 0.3, levels: 2), box,
                            everyElement: true, points: 800)
        }
        try expectExact(probe, "sharp boxes, one level", PrimitiveRepeat(position: .corners, size: 0.45, levels: 1),
                        Self.formula(.box), everyElement: true, points: 800)

        try expectExact(probe, "default recipe", PrimitiveRepeat(), sphere, everyElement: false)
        try expectExact(probe, "gap and part-grown", PrimitiveRepeat(size: 0.5, gap: 0.3, levels: 2.4), sphere, everyElement: true)
        try expectExact(probe, "icosahedral bloom", PrimitiveRepeat(polytope: .icosahedron, position: .corners, size: 0.3, levels: 3),
                        sphere, everyElement: false)

        // Each level with its own size and position, on one polytope.
        let varied = PrimitiveRepeat(size: 0.4, levels: 3, rules: [
            RepeatLevelRule(), RepeatLevelRule(position: .faces, size: 0.4),
            RepeatLevelRule(position: .corners, size: 0.25), RepeatLevelRule(position: .edges, size: 0.2, gap: 0.2),
        ])
        try expectExact(probe, "sizes and positions by level", varied, sphere, everyElement: false)
        try expectExact(probe, "two levels by level, every element",
                        PrimitiveRepeat(size: 0.4, levels: 2, rules: [RepeatLevelRule(), RepeatLevelRule(position: .edges, size: 0.3),
                                                                      RepeatLevelRule(position: .corners, size: 0.3)]),
                        sphere, everyElement: true, points: 1_000)

        // Hidden levels are folded all the same.
        try expectExact(probe, "hidden parent and second level",
                        PrimitiveRepeat(size: 0.4, levels: 3, rules: [RepeatLevelRule(mode: .hidden), RepeatLevelRule(),
                                                                      RepeatLevelRule(mode: .hidden)]),
                        sphere, everyElement: false)
        try expectExact(probe, "show from 2", PrimitiveRepeat(size: 0.4, levels: 3, showFrom: 2), sphere, everyElement: false)
        // A hidden level's shape is never measured, so it may be a bound.
        try expectExact(probe, "hidden octahedra carry balls",
                        PrimitiveRepeat(size: 0.4, levels: 2, rules: [
                            RepeatLevelRule(), RepeatLevelRule(mode: .hidden, shape: RepeatLevelShape(.octahedron))]),
                        sphere, everyElement: true, points: 1_000)

        // A shape of its own on a level, and shapes of revolution above and below a polygon.
        try expectExact(probe, "boxes on a ball, balls on the boxes",
                        PrimitiveRepeat(size: 0.35, levels: 2, rules: [
                            RepeatLevelRule(), RepeatLevelRule(shape: RepeatLevelShape(kind: .box, a: 0.8, b: 0.1)),
                            RepeatLevelRule(shape: RepeatLevelShape(.sphere))]),
                        sphere, everyElement: true, points: 800)
        for kind in [FractalPrimitiveKind.cylinder, .capsule] {
            try expectExact(probe, "\(kind) on polygon faces",
                            PrimitiveRepeat(polytope: .polygon, sides: 6, position: .faces, size: 0.4, levels: 2),
                            Self.formula(kind), everyElement: true, points: 800)
        }
        try expectExact(probe, "a torus over a cylinder",
                        PrimitiveRepeat(polytope: .polygon, sides: 5, position: .faces, size: 0.3, levels: 1, rules: [
                            RepeatLevelRule(), RepeatLevelRule(shape: RepeatLevelShape(kind: .torus, a: 1, b: 0.25))]),
                        Self.formula(.cylinder), everyElement: true, points: 800)
    }

    @Test("Breaking one condition of exactness is named, and nothing else is")
    func exactnessNamesItsReason() {
        let sphere = Self.formula(.sphere)
        func reasons(_ recipe: PrimitiveRepeat, _ formula: FormulaParams) -> Set<RepeatSafeReason>? {
            if case .safe(let reasons) = recipe.exactness(for: formula) { return reasons }
            return nil
        }
        let small = PrimitiveRepeat(size: 0.2, levels: 3)
        #expect(small.exactness(for: sphere) == .exact)
        // Exactness is a property of the recipe, switched on or not.
        var off = small
        off.isEnabled = false
        #expect(off.exactness(for: sphere) == .exact)

        var turned = small, tilted = small
        turned.turn = 20
        tilted.updateRule(2) { $0.tilt = -15 }
        #expect(reasons(turned, sphere) == [.turned])
        #expect(reasons(tilted, sphere) == [.turned])

        var mixed = small
        mixed.updateRule(2) { $0.polytope = .octahedron }
        #expect(reasons(mixed, sphere) == [.mixedPolytopes])
        // The first level has no level before it, levels may all leave the
        // recipe's polytope together, and sides only shape a polygon.
        var firstOnly = PrimitiveRepeat(size: 0.2, levels: 1), together = small, sides = small
        firstOnly.updateRule(1) { $0.polytope = .octahedron }
        for level in 1...3 { together.updateRule(level) { $0.polytope = .octahedron } }
        sides.updateRule(2) { $0.sides = 3 }
        #expect(firstOnly.exactness(for: sphere) == .exact)
        #expect(together.exactness(for: sphere) == .exact)
        #expect(sides.exactness(for: sphere) == .exact)
        var polygon = PrimitiveRepeat(polytope: .polygon, sides: 6, position: .faces, size: 0.2, levels: 2)
        #expect(polygon.exactness(for: sphere) == .exact)
        polygon.updateRule(2) { $0.sides = 5 }
        #expect(reasons(polygon, sphere) == [.mixedPolytopes])

        // A capsule stands along y: the cube's y = z mirror through a face site changes it.
        #expect(reasons(PrimitiveRepeat(size: 0.15, levels: 3), Self.formula(.capsule)) == [.shapeLacksSymmetry])
        var lastOnly = small
        lastOnly.updateRule(3) { $0.shape = RepeatLevelShape(.capsule) }
        #expect(reasons(lastOnly, sphere) == [.shapeLacksSymmetry])
        // Hidden, its shape is never measured.
        lastOnly.updateRule(3) { $0.mode = .hidden }
        #expect(lastOnly.exactness(for: sphere) == .exact)

        #expect(reasons(PrimitiveRepeat(size: 0.7, gap: -0.5, levels: 1), sphere) == [.crossesWall])
        // Deeper levels reach further than the first alone.
        #expect(PrimitiveRepeat(size: 0.6, levels: 1).exactness(for: sphere) == .exact)
        #expect(reasons(PrimitiveRepeat(size: 0.6, levels: 6), sphere) == [.crossesWall])

        #expect(reasons(small, Self.formula(.octahedron)) == [.shapeIsBound])
        var boundLevel = small
        boundLevel.updateRule(1) { $0.shape = RepeatLevelShape(kind: .superquadric, a: 1, b: 4) }
        #expect(reasons(boundLevel, sphere) == [.shapeIsBound])

        var blended = small, blendedLevel = small
        blended.blend = 0.2
        blendedLevel.updateRule(3) { $0.blend = 0.05 }
        #expect(reasons(blended, sphere) == [.blended])
        #expect(reasons(blendedLevel, sphere) == [.blended])

        for combine in [RepeatCombine.subtract, .intersect] {
            var carved = small
            carved.updateRule(2) { $0.combine = combine }
            #expect(reasons(carved, sphere) == [.carved])
        }

        var rotated = sphere
        rotated.rotMatrix1 = simd_float3x3(simd_quatf(angle: 0.4, axis: simd_normalize(SIMD3<Float>(1, 2, 3))))
        FormulaCatalog.normalizeRotationFlags(&rotated)
        #expect(reasons(small, rotated) == [.rotatedPrimitive])

        // Several at once, and a shape that cannot repeat at all.
        var many = small
        many.turn = 10
        many.blend = 0.1
        many.updateRule(1) { $0.combine = .subtract }
        #expect(reasons(many, sphere) == [.turned, .blended, .carved])
        // A tetrahedron is a bound, and no axis plane is one of its mirrors.
        #expect(reasons(small, Self.formula(.tetrahedron))?.isSuperset(of: [.shapeIsBound, .shapeLacksSymmetry]) == true)
        #expect(reasons(small, Self.formula(.gyroid)) == [.shapeIsBound])
    }

    // MARK: - Safety

    /// A recipe with rules on every level, drawn from the whole range of each value.
    private static func randomRecipe(_ index: Int, _ generator: inout SplitMix) -> (PrimitiveRepeat, FormulaParams) {
        func chance(_ share: Float, _ g: inout SplitMix) -> Bool { Float.random(in: 0..<1, using: &g) < share }
        func shape(_ offset: Int, _ g: inout SplitMix) -> RepeatLevelShape {
            var shape = RepeatLevelShape(repeatable[(index * 7 + offset * 3) % repeatable.count])
            shape.a *= Float.random(in: 0.5...1.4, using: &g)
            shape.b *= Float.random(in: 0.5...1.4, using: &g)
            return shape
        }
        var r = PrimitiveRepeat(polytope: RepeatPolytope.allCases.randomElement(using: &generator)!,
                                sides: Int.random(in: PrimitiveRepeat.sidesRange, using: &generator),
                                position: RepeatPosition.allCases.randomElement(using: &generator)!,
                                size: Float.random(in: 0.15...0.7, using: &generator),
                                gap: Float.random(in: -0.5...0.5, using: &generator),
                                turn: chance(0.5, &generator) ? 0 : Float.random(in: -180...180, using: &generator),
                                tilt: chance(0.5, &generator) ? 0 : Float.random(in: -90...90, using: &generator),
                                levels: Float.random(in: 0.4...4, using: &generator),
                                showFrom: chance(0.7, &generator) ? 0 : Int.random(in: 1...3, using: &generator),
                                blend: chance(0.5, &generator) ? 0 : Float.random(in: 0.02...0.5, using: &generator))
        for level in 0...4 {
            var rule = RepeatLevelRule()
            let mode = Float.random(in: 0..<1, using: &generator)
            rule.mode = mode < 0.72 ? .draw : mode < 0.9 ? .hidden : .skip
            if chance(0.6, &generator) { rule.combine = RepeatCombine.allCases.randomElement(using: &generator)! }
            if chance(0.3, &generator) { rule.polytope = RepeatPolytope.allCases.randomElement(using: &generator)! }
            if chance(0.3, &generator) { rule.sides = Int.random(in: PrimitiveRepeat.sidesRange, using: &generator) }
            if chance(0.3, &generator) { rule.position = RepeatPosition.allCases.randomElement(using: &generator)! }
            if chance(0.3, &generator) { rule.size = Float.random(in: 0.1...0.7, using: &generator) }
            if chance(0.3, &generator) { rule.gap = Float.random(in: -0.6...0.6, using: &generator) }
            if chance(0.3, &generator) { rule.turn = Float.random(in: -180...180, using: &generator) }
            if chance(0.3, &generator) { rule.tilt = Float.random(in: -90...90, using: &generator) }
            if chance(0.4, &generator) { rule.blend = Float.random(in: 0...0.5, using: &generator) }
            if chance(0.6, &generator) { rule.shape = shape(level, &generator) }
            if chance(0.3, &generator) { rule.colour = Float.random(in: 0...1, using: &generator) }
            r.rules.append(rule)
        }
        r.isKepler = index % 5 == 4
        return (r.sanitized, formula(repeatable[index % repeatable.count]))
    }

    @Test("Any recipe with rules is safe to march: its value never changes faster than the point moves")
    func rulesStayLipschitz() async throws {
        let probe = try await Probe()
        var generator = SplitMix(state: 2026)
        var levelShapes = Set<FractalPrimitiveKind>(), combines = Set<RepeatCombine>(), modes = Set<RepeatLevelMode>()
        let steps = Self.directions(600, seed: 41)
        for index in 0..<120 {
            let (recipe, formula) = Self.randomRecipe(index, &generator)
            let plan = try #require(recipe.resolved(for: formula))
            for level in plan.levels where level.isDrawn {
                levelShapes.insert(level.shape.kind)
                combines.insert(level.combine)
            }
            recipe.rules.forEach { modes.insert($0.mode) }
            let extent = max(plan.parentShape.kind.boundingRadius(plan.parentShape.a, plan.parentShape.b),
                             plan.levels.first?.tailReach ?? 0)
            // Most points among the copies, a share of them far outside.
            let points = Self.points(450, within: extent * 1.3, seed: UInt64(index) &+ 100)
                + Self.points(150, within: extent * 12, seed: UInt64(index) &+ 500)
            let moved = points.indices.map { points[$0] + steps[$0] * (extent * [0.0005, 0.01, 0.15][$0 % 3]) }
            let before = try probe.distances(recipe, formula, points)
            let after = try probe.distances(recipe, formula, moved)
            var worst: Float = 0
            for i in points.indices {
                worst = max(worst, abs(before[i] - after[i]) - simd_distance(points[i], moved[i]) * (1 + 1e-3) - 1e-5)
            }
            #expect(worst <= 0, "recipe \(index) changes \(worst) faster than the point moves: \(recipe)")
        }
        // The sample reached every shape, operator and mode.
        #expect(levelShapes == Set(Self.repeatable))
        #expect(combines == Set(RepeatCombine.allCases) && modes == Set(RepeatLevelMode.allCases))
    }

    // MARK: - Operators

    /// The recipe drawing one level alone, added and unblended: that level's own field.
    private static func only(_ level: Int, of recipe: PrimitiveRepeat) -> PrimitiveRepeat {
        var one = recipe
        one.showFrom = 0
        for number in 0...Int(recipe.levels.rounded(.up)) {
            one.updateRule(number) { rule in
                if rule.mode != .skip { rule.mode = number == level ? .draw : .hidden }
                if number == level {
                    rule.combine = .add
                    rule.blend = 0
                }
            }
        }
        return one
    }

    /// The walk's result against the table of derivations section 3, applied
    /// on the CPU to each drawn level's own field in level order.
    private func expectWalkCombinesLevels(_ probe: Probe, _ name: String, _ recipe: PrimitiveRepeat,
                                          _ formula: FormulaParams, points count: Int = 1_200) throws {
        let plan = try #require(recipe.resolved(for: formula))
        let extent = max(plan.parentShape.kind.boundingRadius(plan.parentShape.a, plan.parentShape.b),
                         plan.levels.first?.tailReach ?? 0)
        let points = Self.points(count * 2 / 3, within: extent * 1.2, seed: 77) + Self.points(count / 3, within: extent * 15, seed: 78)
        var expected = [Float](repeating: 3_600, count: points.count)
        if plan.parentIsDrawn {
            let parent = try probe.distances(Self.only(0, of: recipe), formula, points)
            expected = zip(expected, parent).map { min($0, $1) }
        }
        var scale: Float = 1
        for level in plan.levels {
            scale *= level.ratio
            guard level.isDrawn else { continue }
            let own = try probe.distances(Self.only(level.number, of: recipe), formula, points)
            let width = level.blend * scale
            for i in points.indices {
                let held = expected[i], v = own[i]
                func soften(_ gap: Float) -> Float {
                    guard width > 0 else { return 0 }
                    let h = max(width - abs(gap), 0) / width
                    return h * h * width * 0.25
                }
                switch level.combine {
                case .add: expected[i] = min(held, v) - soften(held - v)
                case .subtract: expected[i] = max(held, -v) + soften(held + v)
                case .intersect: expected[i] = max(held, v) + soften(held - v)
                }
            }
        }
        let got = try probe.distances(recipe, formula, points)
        var worst: Float = 0
        for i in points.indices { worst = max(worst, abs(got[i] - expected[i]) - 2e-5 * (1 + abs(expected[i]))) }
        #expect(worst <= 0, "\(name): the walk is \(worst) away from its levels combined")
    }

    @Test("Adding, subtracting and intersecting levels, hard or blended, near and far, is the table applied level by level")
    func operatorsAndEarlyOut() async throws {
        let probe = try await Probe()
        let sphere = Self.formula(.sphere)
        func recipe(_ combines: [RepeatCombine], blend: Float, size: Float = 0.5, gap: Float = -0.3) -> PrimitiveRepeat {
            PrimitiveRepeat(size: size, gap: gap, levels: Float(combines.count), blend: blend,
                            rules: [RepeatLevelRule()] + combines.map { RepeatLevelRule(combine: $0) })
        }
        for blend: Float in [0, 0.25] {
            try expectWalkCombinesLevels(probe, "add \(blend)", recipe([.add, .add, .add, .add], blend: blend), sphere)
            try expectWalkCombinesLevels(probe, "subtract \(blend)", recipe([.subtract, .add, .subtract], blend: blend), sphere)
            try expectWalkCombinesLevels(probe, "intersect \(blend)", recipe([.add, .intersect, .add, .add], blend: blend), sphere)
            try expectWalkCombinesLevels(probe, "all three \(blend)", recipe([.intersect, .subtract, .add, .subtract], blend: blend, size: 0.6, gap: -0.45), sphere)
            // Shapes whose value is only a bound stop the walk later, never wrongly.
            for kind in [FractalPrimitiveKind.octahedron, .ellipsoid, .pyramid, .tetrahedron, .superquadric, .hexagonalPrism] {
                try expectWalkCombinesLevels(probe, "\(kind) \(blend)", recipe([.add, .subtract, .add], blend: blend), Self.formula(kind))
            }
        }
        // Each level its own shape, polytope, turn and blend, with a hidden level between.
        let mixed = PrimitiveRepeat(polytope: .icosahedron, position: .corners, size: 0.45, gap: -0.2, turn: 25, levels: 3.6, blend: 0.1, rules: [
            RepeatLevelRule(colour: 0.2),
            RepeatLevelRule(combine: .subtract, shape: RepeatLevelShape(.dodecahedron)),
            RepeatLevelRule(mode: .hidden, polytope: .cube, position: .faces, tilt: 20),
            RepeatLevelRule(polytope: .polygon, sides: 5, position: .edges, size: 0.6, blend: 0.4, shape: RepeatLevelShape(.ellipsoid)),
            RepeatLevelRule(combine: .subtract, blend: 0, shape: RepeatLevelShape(.cone)),
        ])
        try expectWalkCombinesLevels(probe, "mixed", mixed, Self.formula(.box, 1, 0.3))
        try expectWalkCombinesLevels(probe, "show from", PrimitiveRepeat(size: 0.5, levels: 4, showFrom: 2, blend: 0.2), Self.formula(.torus))
    }

    @Test("A skipped level is the recipe without it; a hidden level changes no other level")
    func skipAndHidden() async throws {
        let probe = try await Probe()
        let formula = Self.formula(.box, 1, 0.2)
        let rules = [
            RepeatLevelRule(colour: 0.1),
            RepeatLevelRule(position: .corners, size: 0.5),
            RepeatLevelRule(combine: .subtract, polytope: .octahedron, gap: -0.3, shape: RepeatLevelShape(.sphere)),
            RepeatLevelRule(size: 0.6, turn: 30, blend: 0.2, shape: RepeatLevelShape(.cylinder), colour: 0.8),
            RepeatLevelRule(position: .edges, shape: RepeatLevelShape(.octahedron)),
        ]
        let points = Self.points(1_500, within: 6, seed: 3)
        for (levels, showFrom): (Float, Int) in [(4, 0), (3.4, 0), (4, 2), (2.5, 1)] {
            let whole = PrimitiveRepeat(size: 0.4, levels: levels, showFrom: showFrom, rules: rules)
            let newest = Int(levels.rounded(.up))
            for level in 1...newest {
                var skipped = whole
                skipped.updateRule(level) { $0.mode = .skip }
                // The same recipe with the level taken out and later levels moved up.
                var without = whole
                without.rules.remove(at: level)
                without.levels = level == newest ? Float(newest - 1) : levels - 1
                without.showFrom = showFrom > level ? showFrom - 1 : showFrom
                // Show From at a skipped newest level has no level left to show.
                guard !(level == newest && showFrom >= newest) else { continue }
                let a = try #require(skipped.gpuRecord(for: formula)), b = try #require(without.gpuRecord(for: formula))
                #expect(withUnsafeBytes(of: a) { Data($0) } == withUnsafeBytes(of: b) { Data($0) },
                        "levels \(levels), show from \(showFrom), skipping \(level)")
                let got = try probe.run(probe.repeated, points, formula: formula, record: a)
                let want = try probe.run(probe.repeated, points, formula: formula, record: b)
                #expect(got == want)
                #expect(skipped.shapeCount == without.shapeCount)

                var hidden = whole
                hidden.updateRule(level) { $0.mode = .hidden }
                try expectWalkCombinesLevels(probe, "levels \(levels), show from \(showFrom), hiding \(level)", hidden, formula,
                                             points: 600)
            }
        }
        // Skipping the first level moves the guide to the next one walked.
        var first = PrimitiveRepeat(size: 0.4, levels: 2, rules: rules)
        first.updateRule(1) { $0.mode = .skip }
        let record = try #require(first.gpuRecord(for: formula, showOutline: true))
        #expect(record.header.x == 1 && record.header.z > 0)
        // The second level is the one with a ball of its own.
        #expect(record[level: 0].step1.w == Float(FractalPrimitiveKind.sphere.selector))
    }

    // MARK: - Colour

    @Test("Each hit reports the level that owns it, with that level's own color where it has one")
    func levelColour() async throws {
        let probe = try await Probe()
        let formula = Self.formula(.sphere)
        /// Owning level, its color, and the two numbers the Iterations mapping divides.
        func owners(_ recipe: PrimitiveRepeat, _ x: [SIMD3<Float>]) throws -> [SIMD4<Float>] {
            try probe.dispatch(probe.sample, x, uniforms: Probe.uniforms(formula, #require(recipe.gpuRecord(for: formula))),
                               as: SIMD4<Float>.self)
        }
        // Cube faces, half size: level 1 is centred at 1.5 with radius 0.5, level 2 at 2.25 with 0.25.
        let onAxis = [SIMD3<Float>(0.5, 0, 0), SIMD3(1.5, 0, 0), SIMD3(2.25, 0, 0)]
        let plain = try owners(PrimitiveRepeat(size: 0.5, levels: 2), onAxis)
        // By level: the middle of each level's share of the gradient.
        #expect(plain == [SIMD4(0, -1, 1, 6), SIMD4(1, -1, 3, 6), SIMD4(2, -1, 5, 6)])

        let coloured = PrimitiveRepeat(size: 0.5, levels: 2, rules: [
            RepeatLevelRule(colour: 0.25), RepeatLevelRule(), RepeatLevelRule(colour: 1)])
        // 0.25 of 65536 steps; 1 stops one step short, where the mapping would wrap to 0.
        #expect(try owners(coloured, onAxis) == [SIMD4(0, 0.25, 16_384, 65_536), SIMD4(1, -1, 3, 6), SIMD4(2, 1, 65_535, 65_536)])

        // A skipped level leaves no gap in the count: level 2 is the first walked.
        var skipping = coloured
        skipping.updateRule(1) { $0.mode = .skip }
        let walked = try owners(skipping, [SIMD3(0.5, 0, 0), SIMD3(1.5, 0, 0)])
        #expect(walked == [SIMD4(0, 0.25, 16_384, 65_536), SIMD4(1, 1, 65_535, 65_536)])

        // Carving: balls of radius 0.5 centred 0.75 out, taken from the parent.
        // A carved wall belongs to the level that carved it, the rest to the parent.
        var carved = PrimitiveRepeat(size: 0.5, gap: -0.5, levels: 1, rules: [
            RepeatLevelRule(colour: 0.5), RepeatLevelRule(combine: .subtract, colour: 0.75)])
        let wall = SIMD3<Float>(0.2, 0, 0), skin = simd_normalize(SIMD3<Float>(1, 1, 1)) * 0.95
        #expect(try owners(carved, [wall, skin]) == [SIMD4(1, 0.75, 49_152, 65_536), SIMD4(0, 0.5, 32_768, 65_536)])
        #expect(try probe.distances(carved, formula, [wall, skin]).map { ($0 * 1e4).rounded() } == [-500, -500])
        // Intersecting: what is left is bounded by the parent outside and by the balls inside.
        carved.updateRule(1) { $0.combine = .intersect }
        let rim = SIMD3<Float>(0.9, 0, 0), inner = SIMD3<Float>(0.3, 0, 0)
        #expect(try owners(carved, [rim, inner]) == [SIMD4(0, 0.5, 32_768, 65_536), SIMD4(1, 0.75, 49_152, 65_536)])
        #expect(try probe.distances(carved, formula, [rim, inner]).map { ($0 * 1e4).rounded() } == [-1_000, -500])
    }

    @Test("A level's own color reaches the shader whole, wins over its place on the gradient, and is saved")
    func ownColour() async throws {
        let probe = try await Probe()
        let formula = Self.formula(.sphere)
        let recipe = PrimitiveRepeat(size: 0.5, levels: 2, rules: [
            RepeatLevelRule(colour: 0.5, ownColour: SIMD3(1, 0, 0.2)), RepeatLevelRule(ownColour: SIMD3(0, 1, 0))])
        let hits: [SIMD4<Float>] = try probe.dispatch(
            probe.sample, [SIMD3(0.5, 0, 0), SIMD3(1.5, 0, 0), SIMD3(2.25, 0, 0)],
            uniforms: Probe.uniforms(formula, #require(recipe.gpuRecord(for: formula))), as: SIMD4<Float>.self)
        // A count of -1 says the number before it is red, green and blue. Level 2 keeps the gradient.
        #expect(hits.map(\.z) == [Float(255 << 16 | 51), Float(255 << 8), 5] && hits.map(\.w) == [-1, -1, 6])

        let saved = try JSONDecoder().decode(PrimitiveRepeat.self, from: JSONEncoder().encode(recipe))
        #expect(saved == recipe)
        let odd = #"{"rules":[{"ownColour":[2,-1,0.5]},{"ownColour":[1]},{"ownColour":"red","size":0.3}]}"#
        let read = try JSONDecoder().decode(PrimitiveRepeat.self, from: Data(odd.utf8))
        #expect(read.rules.map(\.ownColour) == [SIMD3(1, 0, 0.5), nil, nil] && read.rules[2].size == 0.3)
    }

    @Test("The picture's copies are where the shader draws them, turned and tilted too")
    func pictureMatchesShader() async throws {
        let probe = try await Probe()
        let formula = Self.formula(.sphere)
        for recipe in [PrimitiveRepeat(size: 0.4, levels: 2), PrimitiveRepeat(polytope: .octahedron, position: .corners, size: 0.35, gap: 0.3, turn: 25, tilt: 20, levels: 2),
                       PrimitiveRepeat(polytope: .icosahedron, position: .corners, size: 0.2, levels: 1), PrimitiveRepeat(polytope: .polygon, sides: 5, position: .edges, size: 0.3, levels: 2),
                       PrimitiveRepeat(size: 0.3, levels: 2, rules: [RepeatLevelRule(), RepeatLevelRule(), RepeatLevelRule(polytope: .octahedron, position: .corners)])] {
            let balls = RepeatPicture.model(recipe, formula).balls
            #expect(balls.count > 10)
            // At the middle of any ball the scene is at least that ball's radius deep.
            let depths = try probe.distances(recipe, formula, balls.map(\.place))
            for (ball, depth) in zip(balls, depths) { #expect(depth <= -ball.radius * 0.98, "\(recipe.polytope) level \(ball.level): \(depth) for \(ball.radius)") }
        }
    }

    // MARK: - Kepler's solids

    @Test("Kepler's solids each fit between two spheres, with his ratios")
    func keplerSpacing() {
        // Sphere radii with Earth's at 1, each the inner radius of the solid outside it.
        let spheres = PrimitiveRepeat.keplerSpheres
        let expected: [Float] = [6.539, 3.775, 1.258, 1, 0.795, 0.459]
        #expect(zip(spheres, expected).allSatisfy { abs($0 / spheres[3] - $1) < 1e-3 })
        var recipe = PrimitiveRepeat(position: .corners, isKepler: true)
        #expect(recipe.shapeCount == 1 + 8 + 4 + 20 + 12 + 6)
        recipe.levels = 8
        #expect(recipe.sanitized.levels == 5)
    }

    @Test("Kepler's solids measure the true distance to every edge and every copy placed one by one")
    func keplerIsExact() async throws {
        let probe = try await Probe()
        let formula = Self.formula(.sphere)
        let points = Self.points(3_000, within: 2.4, seed: 1596)
            + Self.points(1_000, within: 0.5, seed: 1597) + Self.points(200, within: 20, seed: 1598)
        for position in RepeatPosition.allCases {
            for levels: Float in [2, 4.5, 5] {
                let recipe = PrimitiveRepeat(position: position, isKepler: true, size: 0.15, levels: levels)
                #expect(recipe.exactness(for: formula) == .exact, "\(position)")
                var balls = [(SIMD3<Float>.zero, 0.15 * PrimitiveRepeat.keplerSpheres[5])]
                var edges: [(SIMD3<Float>, SIMD3<Float>, Float)] = []
                for index in 0..<Int(levels.rounded(.up)) {
                    let grown = min(levels - Float(index), 1)
                    let frame = PolytopeFrame(PrimitiveRepeat.keplerSolids[index], sides: 6)
                    let radius = 2 * PrimitiveRepeat.keplerSpheres[index]
                    balls += frame.directions(position).map { ($0 * radius * frame.radius(position), 0.075 * radius * grown) }
                    let corners = frame.directions(.corners).map { $0 * radius }
                    edges += frame.edges(corners: frame.directions(.corners)).map {
                        (corners[$0.0], corners[$0.1], kRepeatEdgeThickness * radius * grown)
                    }
                }
                let truth = points.map { p in
                    let ball = balls.map { simd_distance(p, $0.0) - $0.1 }.min()!
                    let edge = edges.map { a, b, thickness in
                        let t = min(max(simd_dot(p - a, b - a) / simd_length_squared(b - a), 0), 1)
                        return simd_distance(p, a + (b - a) * t) - thickness
                    }.min()!
                    return min(ball, edge)
                }
                let got = try probe.distances(recipe, formula, points)
                let worst = zip(got, truth).filter { $1 > 1e-3 }.map { abs($0 - $1) }.max()!
                #expect(worst < 2e-4, "\(position) \(levels): off by \(worst)")
            }
        }
    }

    @Test("Kepler's solids are saved, and a recipe without them is saved as before")
    func keplerPersistence() throws {
        let recipe = PrimitiveRepeat(position: .corners, isKepler: true, size: 0.15, rules: [RepeatLevelRule(mode: .hidden)])
        #expect(try JSONDecoder().decode(PrimitiveRepeat.self, from: JSONEncoder().encode(recipe)) == recipe)
        #expect(try !String(decoding: JSONEncoder().encode(PrimitiveRepeat()), as: UTF8.self).contains("isKepler"))
    }

    // MARK: - Before levels had rules

    /// The one record every level shared, worked out as it was then.
    private static func recordBeforeLevels(_ recipe: PrimitiveRepeat, _ formula: FormulaParams, reach: Float? = nil) -> [SIMD4<Float>] {
        let kind = FractalPrimitiveKind(rawSelector: FormulaCatalog.getParam(formula, index: 0))!
        let r = recipe.sanitized
        let a = FormulaCatalog.getParam(formula, index: 1)
        let b = FormulaCatalog.getParam(formula, index: 2)
        let frame = PolytopeFrame(r)
        let u = frame.points[r.position.index]
        let tiltAxis = frame.mirrors[r.position == .corners ? 1 : 0]
        let turn = simd_quatf(angle: r.tilt * .pi / 180, axis: tiltAxis)
            * simd_quatf(angle: r.turn * .pi / 180, axis: u)
        let contact = kind.contactExtent(along: u, a, b)
            + r.size * kind.contactExtent(along: turn.act(-u), a, b)
        let distance = contact * (1 + r.gap)
        let centre = u * distance
        let step = simd_float3x3(turn) * (1 / r.size)
        return [
            SIMD4(frame.mirrors[0], r.size), SIMD4(frame.mirrors[1], r.levels),
            SIMD4(frame.mirrors[2], Float(min(r.showFrom, Int(r.levels.rounded(.up))))), SIMD4(centre, r.blend),
            SIMD4(step.columns.0, reach ?? max(kind.boundingRadius(a, b), distance / (1 - r.size))),
            SIMD4(step.columns.1, Float(wallPasses(r.polytope, sides: r.sides))), SIMD4(step.columns.2, 0),
        ]
    }

    @Test("A recipe without rules draws what it drew before levels had rules")
    func withoutRulesNothingChanges() async throws {
        let probe = try await Probe()
        let presets: [(FractalPrimitiveKind, PrimitiveRepeat)] = PrimitiveRepeatPreset.all
            .filter { $0.recipe.rules.isEmpty }.map { ($0.primitive, $0.recipe) } + [
            (.sphere, PrimitiveRepeat(levels: 2)),
            (.sphere, PrimitiveRepeat(size: 0.55, gap: -0.15, turn: 35, tilt: 28, levels: 2)),
            (.sphere, PrimitiveRepeat(polytope: .tetrahedron, position: .corners, size: 0.5, turn: 20, levels: 2)),
            (.sphere, PrimitiveRepeat(polytope: .polygon, sides: 5, position: .edges, size: 0.4, tilt: -40, levels: 3)),
            (.sphere, PrimitiveRepeat(size: 0.6, gap: 0.3, turn: 50, tilt: 30, levels: 6.4, blend: 0.3)),
            (.sphere, PrimitiveRepeat(size: 0.5, levels: 2, showFrom: 2)),
            (.sphere, PrimitiveRepeat(size: 0.5, levels: 1.5)),
            (.sphere, PrimitiveRepeat(size: 0.5, levels: 0)),
            (.box, PrimitiveRepeat(size: 0.5, levels: 3)),
            (.torus, PrimitiveRepeat(polytope: .polygon, sides: 7, position: .corners, size: 0.4, levels: 4, blend: 0.2)),
            (.capsule, PrimitiveRepeat(polytope: .octahedron, position: .edges, size: 0.3, levels: 8, showFrom: 3)),
            (.dodecahedron, PrimitiveRepeat(polytope: .dodecahedron, position: .faces, size: 0.4, levels: 4)),
            (.ellipsoid, PrimitiveRepeat(position: .edges, size: 0.35, gap: 0.2, levels: 3.3, blend: 0.15)),
            (.pyramid, PrimitiveRepeat(polytope: .polygon, sides: 4, position: .faces, size: 0.5, levels: 5)),
        ]
        let points = Self.points(1_500, within: 5, seed: 8) + Self.points(1_000, within: 40, seed: 9)
        for (kind, recipe) in presets {
            let formula = Self.formula(kind)
            let uniforms = Probe.uniforms(formula, try #require(recipe.gpuRecord(for: formula)))
            /// x, y: distance and level now. z, w: as they were, with the reach of that time or a given one.
            func compare(reach: Float?) throws -> [SIMD4<Float>] {
                try probe.dispatch(probe.legacy, points, uniforms: uniforms,
                                   extra: Self.recordBeforeLevels(recipe, formula, reach: reach), as: SIMD4<Float>.self)
            }
            let then = try compare(reach: nil)
            // With a reach nothing is beyond, the earlier walk measured every level.
            let everyLevel = try compare(reach: 1e6)
            if kind.isExactOutside {
                // A true distance: the same whichever levels either walk leaves
                // out, to the rounding of two routes into the chamber. Where two
                // levels are equally near, that rounding picks the owner.
                for sample in [then, everyLevel] {
                    #expect(sample.allSatisfy { abs($0.x - $0.z) <= 2e-5 * (1 + abs($0.x)) }, "\(kind) \(recipe)")
                    // So the levels up to the lower of the two owners already
                    // measure what all of them do.
                    for owner in Set(sample.filter { $0.y != $0.w }.map { min($0.y, $0.w) }) {
                        var upToOwner = recipe
                        upToOwner.levels = owner
                        let distances = try probe.distances(upToOwner, formula, points)
                        #expect(zip(sample, distances).allSatisfy {
                            $0.y == $0.w || min($0.y, $0.w) != owner || abs($0.x - $1) <= 2e-5 * (1 + abs($1))
                        }, "\(kind) \(recipe)")
                    }
                }
            } else {
                // A shape that is only a bound measures less than the way to its
                // bounding ball, so the earlier walk could leave out a level
                // that was nearer than what it held. The walk now keeps every
                // such level: it agrees with the earlier one measuring all
                // levels (to rounding, the levels being written out one by
                // one), and is never above the earlier one as it was.
                #expect(everyLevel.allSatisfy { abs($0.x - $0.z) <= 2e-5 * (1 + abs($0.x)) && $0.y == $0.w }, "\(kind) \(recipe)")
                #expect(then.allSatisfy { $0.x <= $0.z + 2e-5 * (1 + abs($0.x)) }, "\(kind) \(recipe)")
            }
        }
    }

    @Test("A pipeline with the recipe compiled in as literals draws what the uniforms draw")
    func bakedRecipe() async throws {
        let probe = try await Probe()
        let formula = Self.formula(.box, 1, 0.2)
        // Every level differs, so a record read at the wrong index shows.
        let recipe = PrimitiveRepeat(polytope: .icosahedron, position: .corners, size: 0.45, gap: -0.2, turn: 25, levels: 7.5, blend: 0.1, rules: [
            RepeatLevelRule(colour: 0.2),
            RepeatLevelRule(combine: .subtract, shape: RepeatLevelShape(.dodecahedron)),
            RepeatLevelRule(mode: .hidden, polytope: .cube, position: .faces, tilt: 20),
            RepeatLevelRule(polytope: .polygon, sides: 5, position: .edges, size: 0.6, blend: 0.4, shape: RepeatLevelShape(.ellipsoid)),
            RepeatLevelRule(size: 0.55, gap: 0.1, shape: RepeatLevelShape(.cone), colour: 0.7),
            RepeatLevelRule(polytope: .tetrahedron, size: 0.5, turn: -40),
            RepeatLevelRule(polytope: .octahedron, position: .faces, size: 0.65, blend: 0, shape: RepeatLevelShape(.torus)),
            RepeatLevelRule(polytope: .dodecahedron, position: .edges, size: 0.7, tilt: -10, colour: 0.9),
        ])
        let record = try #require(recipe.gpuRecord(for: formula, showOutline: true))
        #expect(record.header.x == 7.5)
        let uniforms = Probe.uniforms(formula, record)
        let points = Self.points(2_000, within: 4, seed: 13)
        let live = try probe.dispatch(probe.repeated, points, uniforms: uniforms, as: SIMD2<Float>.self)
        // The literals are all the baked pipeline has: the buffer it is given holds another recipe.
        let other = Probe.uniforms(formula, try #require(PrimitiveRepeat(levels: 1).gpuRecord(for: formula)))
        let baked = try probe.dispatch(try await probe.baked(uniforms), points, uniforms: other, as: SIMD2<Float>.self)
        var worst: Float = 0
        for (a, b) in zip(live, baked) { worst = max(worst, abs(a.x - b.x)) }
        #expect(worst < 1e-5, "baked and live differ by \(worst)")
        #expect(zip(live, baked).count { $0.y != $1.y } < points.count / 200)
        #expect(Set(live.map(\.y)).count > 4)
    }

    @Test("Levels, Show From, part-grown copies and the outline reach the shader")
    func levelsAndOutline() async throws {
        let probe = try await Probe()
        let formula = FractalPrimitiveKind.sphere.bundledFormulaParams
        // Cube faces, half size: level 1 is centred at 1.5 with radius 0.5, level 2 at 2.25 with 0.25.
        func values(_ r: PrimitiveRepeat, outline: Bool = false, _ x: [Float]) throws -> [SIMD2<Float>] {
            try probe.run(probe.repeated, x.map { SIMD3($0, 0, 0) }, formula: formula,
                          record: #require(r.gpuRecord(for: formula, showOutline: outline)))
        }
        let two = try values(PrimitiveRepeat(size: 0.5, levels: 2), [0.5, 1.5, 2.25, 3])
        #expect(two.map(\.y) == [0, 1, 2, 2])
        #expect(zip(two, [-0.5, -0.5, -0.25, 0.5]).allSatisfy { abs($0.x - $1) < 1e-4 })
        let hidden = try values(PrimitiveRepeat(size: 0.5, levels: 2, showFrom: 2), [2.25, 1.5])
        #expect(hidden.map(\.y) == [2, 2])
        #expect(hidden[1].x > 0)
        let half = try values(PrimitiveRepeat(size: 0.5, levels: 1.5), [3])
        #expect(abs(half[0].x - 0.625) < 1e-4)
        let zero = try values(PrimitiveRepeat(size: 0.5, levels: 0), [3])
        #expect(abs(zero[0].x - 2) < 1e-4)

        // Outline: the cube's faces are 1.5 away, so its corner is at (1.5, 1.5, 1.5).
        let shown = try #require(PrimitiveRepeat(size: 0.5, levels: 1).gpuRecord(for: formula, showOutline: true))
        let onEdge = try probe.run(probe.repeated, [SIMD3(1.5, 1.5, 1.5), SIMD3(-1.5, 1.5, 0.4)], formula: formula, record: shown)
        #expect(onEdge.allSatisfy { $0.x < 0 && $0.y == -1 })
        // With no level walked, the guide still shows where the first would go.
        let bare = try #require(PrimitiveRepeat(size: 0.5, levels: 0).gpuRecord(for: formula, showOutline: true))
        let stillOnEdge = try probe.run(probe.repeated, [SIMD3(1.5, 1.5, 1.5)], formula: formula, record: bare)
        #expect(stillOnEdge[0].x < 0 && stillOnEdge[0].y == -1)

        // A level with a size, place and shape of its own: rounded boxes of
        // half size 0.3 on the level-1 balls' corners, touching them.
        let ruled = PrimitiveRepeat(size: 0.5, levels: 2, rules: [
            RepeatLevelRule(), RepeatLevelRule(),
            RepeatLevelRule(position: .corners, size: 0.6, shape: RepeatLevelShape(kind: .box, a: 1, b: 0))])
        let diagonal = simd_normalize(SIMD3<Float>(1, 1, 1))
        // Along a corner of the ball at (1.5, 0, 0): the ball ends 0.5 out, the box's far corner 0.5 + 2 * 0.3 * sqrt(3).
        let corner = try probe.run(probe.repeated, [SIMD3(1.5, 0, 0) + diagonal * (0.5 + 0.6 * Float(3).squareRoot() + 0.1)],
                                   formula: formula, record: #require(ruled.gpuRecord(for: formula)))
        #expect(abs(corner[0].x - 0.1) < 1e-4 && corner[0].y == 2)
    }

    // MARK: - Settings

    @Test("Endless shapes and switched-off repeats draw the plain primitive")
    func noRecord() {
        for kind in FractalPrimitiveKind.allCases {
            #expect((PrimitiveRepeat().gpuRecord(for: kind.bundledFormulaParams) != nil) == kind.canRepeat)
        }
        var off = PrimitiveRepeat()
        off.isEnabled = false
        #expect(off.gpuRecord(for: FractalPrimitiveKind.sphere.bundledFormulaParams) == nil)
    }

    @Test("The shape count follows skipped and hidden levels and each level's own polytope and position")
    func shapeCounts() {
        let plain = PrimitiveRepeat(levels: 3)
        #expect(plain.shapeCount == 1 + 6 + 36 + 216)
        #expect(PrimitiveRepeat(levels: 2.2, showFrom: 2).shapeCount == 36 + 216)
        #expect(PrimitiveRepeat(levels: 3, showFrom: 8).shapeCount == 216)
        func with(_ level: Int, _ edit: (inout RepeatLevelRule) -> Void) -> Double {
            var r = plain
            r.updateRule(level, edit)
            return r.shapeCount
        }
        #expect(with(2) { $0.mode = .skip } == 1 + 6 + 36)
        #expect(with(2) { $0.mode = .hidden } == 1 + 6 + 216)
        #expect(with(0) { $0.mode = .hidden } == 6 + 36 + 216)
        #expect(with(2) { $0.position = .corners } == 1 + 6 + 48 + 288)
        #expect(with(1) { $0.polytope = .icosahedron; $0.position = .corners } == 1 + 12 + 72 + 432)
        #expect(with(3) { $0.polytope = .polygon; $0.sides = 5; $0.position = .edges } == 1 + 6 + 36 + 180)
    }

    @Test("A repeat survives a save, tolerates missing fields, and drops only what it cannot read")
    func persistence() throws {
        var geometry = GeometryConfig()
        #expect(try !String(decoding: JSONEncoder().encode(geometry), as: UTF8.self).contains("primitiveRepeats"))
        geometry.primitiveRepeats = [PrimitiveRepeat(polytope: .polygon, sides: 7, position: .edges, size: 0.31, gap: -0.2,
                                                     turn: 12, tilt: -8, levels: 3.4, showFrom: 1, blend: 0.1)]
        let data = try JSONEncoder().encode(geometry)
        #expect(try JSONDecoder().decode(GeometryConfig.self, from: data) == geometry)

        func decode(_ json: String) throws -> [PrimitiveRepeat] {
            try JSONDecoder().decode(GeometryConfig.self, from: Data(#"{"primitiveRepeats":\#(json)}"#.utf8)).primitiveRepeats
        }
        let sparse = try decode(#"[{"size":9,"laterRule":true}]"#)
        #expect(sparse.count == 1 && sparse[0].size == 0.7 && sparse[0].levels == 5)
        #expect(try decode(#"[{"polytope":"unknownSolid"}]"#).isEmpty)
    }

    /// The recipe's stored fields before levels had rules, saved the way Swift saves them.
    private struct RecipeBeforeRules: Codable {
        var id: UUID
        var isEnabled: Bool
        var polytope: RepeatPolytope
        var sides: Int
        var position: RepeatPosition
        var size: Float
        var gap: Float
        var turn: Float
        var tilt: Float
        var levels: Float
        var showFrom: Int
        var blend: Float
    }

    @Test("Rules are saved only where a level differs, and no rule a file holds can cost the repeat")
    func rulesPersistence() throws {
        let plain = PrimitiveRepeat(polytope: .polygon, sides: 7, position: .edges, size: 0.31, gap: -0.2,
                                    turn: 12, tilt: -8, levels: 3.4, showFrom: 1, blend: 0.1)
        let before = RecipeBeforeRules(id: plain.id, isEnabled: true, polytope: .polygon, sides: 7, position: .edges, size: 0.31,
                                       gap: -0.2, turn: 12, tilt: -8, levels: 3.4, showFrom: 1, blend: 0.1)
        var onlyDefaults = plain
        onlyDefaults.rules = [RepeatLevelRule(), RepeatLevelRule(), RepeatLevelRule()]
        // Sorted keys only: without them the order of keys is not fixed from one run to the next.
        for formatting: JSONEncoder.OutputFormatting in [.sortedKeys, [.prettyPrinted, .sortedKeys]] {
            let encoder = JSONEncoder()
            encoder.outputFormatting = formatting
            // Byte for byte what a build without rules wrote.
            #expect(try encoder.encode(plain) == encoder.encode(before))
            #expect(try encoder.encode(onlyDefaults) == encoder.encode(before))
        }
        // A file from such a build reads back as the same recipe.
        let old = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","isEnabled":false,"polytope":"icosahedron","sides":6,"position":"corners","size":0.3,"gap":0,"turn":0,"tilt":0,"levels":4,"showFrom":0,"blend":0}"#
        var expected = PrimitiveRepeat(id: UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF")!,
                                       polytope: .icosahedron, position: .corners, size: 0.3, levels: 4)
        expected.isEnabled = false
        let read = try JSONDecoder().decode(PrimitiveRepeat.self, from: Data(old.utf8))
        #expect(read == expected && read.rules.isEmpty)
        let sorted = JSONEncoder()
        sorted.outputFormatting = .sortedKeys
        #expect(try JSONSerialization.jsonObject(with: sorted.encode(read)) as? NSDictionary
                == JSONSerialization.jsonObject(with: Data(old.utf8)) as? NSDictionary)

        // Every field of a rule comes back.
        let ruled = PrimitiveRepeat(polytope: .icosahedron, position: .corners, size: 0.3, levels: 4, rules: [
            RepeatLevelRule(mode: .hidden, colour: 0.25),
            RepeatLevelRule(),
            RepeatLevelRule(combine: .subtract, polytope: .polygon, sides: 5, position: .edges, size: 0.33, gap: -0.1,
                            turn: 15, tilt: -20, blend: 0.2, shape: RepeatLevelShape(kind: .torus, a: 0.8, b: 0.2), colour: 0.9),
            RepeatLevelRule(mode: .skip, combine: .intersect),
        ])
        let data = try JSONEncoder().encode(ruled)
        let back = try JSONDecoder().decode(PrimitiveRepeat.self, from: data)
        #expect(back == ruled && back.hasSameRecipe(as: ruled))
        #expect(!back.hasSameRecipe(as: PrimitiveRepeat(polytope: .icosahedron, position: .corners, size: 0.3, levels: 4)))
        // Only what a level changes is written; an unchanged level holds its place as an empty rule.
        let saved = try #require((JSONSerialization.jsonObject(with: data) as? [String: Any])?["rules"] as? [[String: Any]])
        #expect(saved.map { Set($0.keys) } == [["mode", "colour"], [], ["combine", "polytope", "sides", "position", "size", "gap",
                                                                        "turn", "tilt", "blend", "shape", "colour"], ["mode", "combine"]])
        var geometry = GeometryConfig()
        geometry.primitiveRepeats = [ruled]
        #expect(try JSONDecoder().decode(GeometryConfig.self, from: JSONEncoder().encode(geometry)) == geometry)

        // Values this build does not know, and entries that are not rules at all.
        let junk = #"""
        {"rules":[
          {"mode":"vanish","combine":"xor","polytope":"hypercube","sides":"six","position":"centres","size":"big",
           "gap":1e40,"turn":null,"tilt":[1],"blend":{"x":1},"shape":{"kind":"teapot","a":1},"colour":7,"later":true},
          5, null, "x",
          {"mode":"hidden","size":9,"sides":99,"gap":-9,"shape":{"kind":"gyroid"},"colour":-3},
          {"combine":"intersect","shape":{"kind":"box","a":"wide","b":1e40}},
          {"mode":"skip","shape":{"kind":"torus","a":100,"b":0}}
        ]}
        """#
        let tolerant = try JSONDecoder().decode(PrimitiveRepeat.self, from: Data(junk.utf8))
        #expect(tolerant.rules == [
            RepeatLevelRule(colour: 1), RepeatLevelRule(), RepeatLevelRule(), RepeatLevelRule(),
            RepeatLevelRule(mode: .hidden, sides: 8, size: 0.7, gap: -0.6, colour: 0),
            RepeatLevelRule(combine: .intersect, shape: RepeatLevelShape(kind: .box, a: 1, b: 0)),
            RepeatLevelRule(mode: .skip, shape: RepeatLevelShape(kind: .torus, a: 6, b: 0.02)),
        ])
        #expect(tolerant.size == 0.45 && tolerant.levels == 5)
        for notRules in [#"{"rules":7}"#, #"{"rules":"all"}"#, #"{"rules":{"mode":"skip"}}"#, #"{"rules":null}"#, #"{"rules":[]}"#] {
            #expect(try JSONDecoder().decode(PrimitiveRepeat.self, from: Data(notRules.utf8)).rules.isEmpty)
        }

        // Values set in code go through the same ranges, and the parent cannot be skipped.
        var edited = PrimitiveRepeat()
        edited.rules = [RepeatLevelRule(mode: .skip), RepeatLevelRule(size: .nan, turn: 999, colour: .infinity)]
            + Array(repeating: RepeatLevelRule(blend: 3), count: 12) + [RepeatLevelRule()]
        let clean = edited.sanitized
        #expect(clean.rules.count == PrimitiveRepeat.maximumLevels + 1)
        #expect(clean.rules[0] == RepeatLevelRule(mode: .hidden) && clean.rules[1] == RepeatLevelRule(turn: 180))
        #expect(clean.rules[8] == RepeatLevelRule(blend: 0.5))
        #expect(clean.sanitized == clean)
        edited.rules = [RepeatLevelRule(), RepeatLevelRule()]
        #expect(edited.sanitized.rules.isEmpty && edited.hasSameRecipe(as: PrimitiveRepeat()))
    }

    @MainActor
    @Test("Switching seeds keeps the repeat; Reset All and older scenes clear it")
    func storeKeepsRepeat() {
        let settings = RenderSettings()
        let store = ControlStateStore(renderSettings: settings)
        settings.withPersistenceSuppressed {
            store.pushConstructionPrimitive(.box)
            store.updatePrimitiveRepeat { $0.position = .edges; $0.size = 3 }
            #expect(settings.primitiveRepeats.first?.size == 0.7)
            store.pushConstructionPrimitive(.octahedron)
            #expect(settings.primitiveRepeats.first?.position == .edges)
            #expect(store.primitiveRepeat == settings.primitiveRepeats.first)

            FractalPreset.fromState(SceneState(capturing: settings, settled: true), name: "t",
                                    embeddedFormula: nil, canonicalOnly: true).apply(to: settings)
            #expect(settings.primitiveRepeats.first?.position == .edges)

            FractalDefaultsStore.factoryScene(keepingShapeOf: settings, formula: nil)
                .apply(to: settings, includePerformance: false, resetEnvironment: true, scope: .session)
            #expect(settings.primitiveRepeats.isEmpty)
        }
    }
}

private extension SIMD4<Float> {
    var xyz3: SIMD3<Float> { SIMD3(x, y, z) }
}
