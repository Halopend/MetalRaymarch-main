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

    // MARK: - Polytopes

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

    @Test("The fold passes reach the first chamber from everywhere")
    func foldPasses() {
        let cases = RepeatPolytope.allCases.filter { $0 != .polygon }.map { ($0, 6) }
            + PrimitiveRepeat.sidesRange.map { (.polygon, $0) }
        for (polytope, sides) in cases {
            let mirrors = PolytopeFrame(polytope, sides: sides).mirrors
            for start in Self.directions(4_000) {
                var p = start
                for _ in 0..<polytope.foldPasses(sides: sides) {
                    for n in mirrors { p -= 2 * min(simd_dot(p, n), 0) * n }
                }
                #expect(mirrors.allSatisfy { simd_dot(p, $0) > -1e-4 }, "\(polytope) \(sides) from \(start)")
            }
        }
    }

    // MARK: - Shader

    /// Distance and level at each point, from the shader the app draws with.
    private struct Probe {
        let device: MTLDevice, queue: MTLCommandQueue
        let repeated: MTLComputePipelineState, single: MTLComputePipelineState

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
            """
            let library = try await device.makeLibrary(source: source, options: nil)
            func pipeline(_ name: String) async throws -> MTLComputePipelineState {
                try await device.makeComputePipelineState(
                    function: library.makeFunction(name: name, constantValues: MTLFunctionConstantValues()))
            }
            repeated = try await pipeline("probeRepeat")
            single = try await pipeline("probeSingle")
        }

        func run(_ pipeline: MTLComputePipelineState, _ points: [SIMD3<Float>], formula: FormulaParams,
                 record: Primitive3DRepeatGPU? = nil) throws -> [SIMD2<Float>] {
            var uniforms = Uniforms()
            uniforms.formulaParams = formula
            uniforms.sceneFields = packedSceneFields(primitives: [], repeatRecord: record)
            let input = try #require(device.makeBuffer(bytes: points, length: points.count * 16))
            let output = try #require(device.makeBuffer(length: points.count * 8))
            let block = try #require(device.makeBuffer(bytes: &uniforms, length: MemoryLayout<Uniforms>.stride))
            let commands = try #require(queue.makeCommandBuffer())
            let encoder = try #require(commands.makeComputeCommandEncoder())
            encoder.setComputePipelineState(pipeline)
            for (index, buffer) in [block, input, output].enumerated() { encoder.setBuffer(buffer, offset: 0, index: index) }
            encoder.dispatchThreads(MTLSize(width: points.count, height: 1, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
            encoder.endEncoding()
            commands.commit()
            commands.waitUntilCompleted()
            #expect(commands.status == .completed)
            return Array(UnsafeBufferPointer(start: output.contents().assumingMemoryBound(to: SIMD2<Float>.self),
                                             count: points.count))
        }
    }

    /// Every copy's centre, scale and level, placed one at a time.
    private static func copies(_ r: PrimitiveRepeat, _ record: Primitive3DRepeatGPU, levels: Int)
        -> [(centre: SIMD3<Float>, scale: Float, level: Int)] {
        // Group elements as matrices, generated by the three reflections.
        func reflection(_ n: SIMD3<Float>) -> simd_float3x3 {
            simd_float3x3(columns: (SIMD3(1, 0, 0) - 2 * n.x * n, SIMD3(0, 1, 0) - 2 * n.y * n, SIMD3(0, 0, 1) - 2 * n.z * n))
        }
        func close(_ a: simd_float3x3, _ b: simd_float3x3) -> Bool {
            simd_distance(a.columns.0, b.columns.0) + simd_distance(a.columns.1, b.columns.1)
                + simd_distance(a.columns.2, b.columns.2) < 1e-3
        }
        var group = [matrix_identity_float3x3]
        var next = 0
        let mirrors = PolytopeFrame(r).mirrors.map(reflection)
        while next < group.count {
            for mirror in mirrors {
                let g = mirror * group[next]
                if !group.contains(where: { close($0, g) }) { group.append(g) }
            }
            next += 1
        }
        let grow = simd_float3x3(record.step0.xyz3, record.step1.xyz3, record.step2.xyz3).inverse
        var round: [(simd_float3x3, SIMD3<Float>)] = [(matrix_identity_float3x3, .zero)]
        var all: [(centre: SIMD3<Float>, scale: Float, level: Int)] = [(.zero, 1, 0)]
        for level in 1...levels {
            var following: [(simd_float3x3, SIMD3<Float>)] = []
            for (basis, origin) in round {
                for g in group {
                    let centre = origin + basis * (g * record.centre.xyz3)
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
                    let sites = PolytopeFrame(r).directions(position).map { $0 * simd_length(record.centre.xyz3) }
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
        let formula = FractalPrimitiveKind.sphere.bundledFormulaParams
        let points = zip(Self.directions(1_000), 0...).map { $0 * (0.2 + Float($1 % 60) * 0.1) }
        for r in [PrimitiveRepeat(), PrimitiveRepeat(size: 0.6, gap: 0.3, turn: 50, tilt: 30, levels: 6.4, blend: 0.3),
                  PrimitiveRepeat(polytope: .icosahedron, position: .corners, size: 0.3, levels: 4)] {
            let record = try #require(r.gpuRecord(for: formula))
            var everything = record
            everything.step0.w = 1e6
            let quick = try probe.run(probe.repeated, points, formula: formula, record: record)
            let full = try probe.run(probe.repeated, points, formula: formula, record: everything)
            #expect(zip(quick, full).allSatisfy { abs($0.x - $1.x) < 1e-5 && $0.y == $1.y })
        }
    }

    @Test("Contact distances and reach agree with every shape the shader draws")
    func extents() async throws {
        let probe = try await Probe()
        let withHoles: Set<FractalPrimitiveKind> = [.torus, .boxFrame, .link]
        let u = Self.directions(400)
        for kind in Self.repeatable {
            var formula = kind.bundledFormulaParams
            for (a, b): (Float, Float) in [(FormulaCatalog.getParam(formula, index: 1), FormulaCatalog.getParam(formula, index: 2)),
                                           (0.7, 0.3), (0.4, 1.3)] {
                FormulaCatalog.setParam(&formula, index: 1, value: a)
                FormulaCatalog.setParam(&formula, index: 2, value: b)
                let extents = u.map { kind.contactExtent(along: $0, a, b) }
                let reach = kind.boundingRadius(a, b)
                let outside = try probe.run(probe.single, u.map { $0 * (reach * 1.001) }, formula: formula)
                #expect(outside.allSatisfy { $0.x > -1e-4 }, "\(kind) \(a) \(b) is wider than its reach")
                let beyond = try probe.run(probe.single, zip(u, extents).map { $0 * ($1 + 0.02) }, formula: formula)
                #expect(beyond.allSatisfy { $0.x > 0 }, "\(kind) \(a) \(b) continues past its contact distance")
                if !withHoles.contains(kind) {
                    let within = try probe.run(probe.single, zip(u, extents).map { $0 * ($1 - 0.02) }, formula: formula)
                    #expect(within.allSatisfy { $0.x < 0 }, "\(kind) \(a) \(b) stops short of its contact distance")
                }
                // The pyramid's distance changes sign at its base without passing through zero.
                if !withHoles.contains(kind) && kind != .pyramid {
                    let surface = try probe.run(probe.single, zip(u, extents).map { $0 * $1 }, formula: formula)
                    #expect(surface.allSatisfy { abs($0.x) < 2e-3 }, "\(kind) \(a) \(b) contact is off the surface")
                }
            }
        }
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
