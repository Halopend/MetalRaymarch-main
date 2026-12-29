import Foundation
import Metal
import Testing
import VerifiedEngine
import simd
@testable import Threshold

/// Step by Step shows a formula's own steps, and says what they do.
@Suite("Step by Step", .usesSharedStore, .serialized)
@MainActor
struct FormulaStepsTests {
    private static let types = FractalModelType.allCases.filter { SteppedFormula.types.contains($0) }
    private static func settings(_ type: FractalModelType) -> RenderSettingsSnapshot {
        var preset = FractalPreset(name: "\(type)"); preset.fractalType = type
        let settings = RenderSettings(); preset.resolved(in: EffectCatalog.current(library: [])).scene.apply(to: settings, includePerformance: false, resetEnvironment: true); return settings.snapshot()
    }
    /// The included scenes that can be shown step by step, for numbers other than the usual ones.
    private static func scenes() -> [(String, RenderSettingsSnapshot)] {
        types.map { ("\($0)", settings($0)) } + PresetManager.bundledPresetsForBenchmark().filter { types.contains($0.fractalType) }.map { preset in
            let settings = RenderSettings(); preset.resolved(in: EffectCatalog.current(library: [])).scene.apply(to: settings, includePerformance: false, resetEnvironment: true); return (preset.name, settings.snapshot())
        }
    }
    private static let points: [SIMD3<Float>] = { var random = Seeded(); return (0..<600).map { _ in SIMD3(.random(in: -2.4...2.4, using: &random), .random(in: -2.4...2.4, using: &random), .random(in: -2.4...2.4, using: &random)) } }()
    private struct Seeded: RandomNumberGenerator { var state: UInt64 = 7; mutating func next() -> UInt64 { state &+= 0x9E3779B97F4A7C15; var z = state; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return z ^ (z >> 31) } }

    /// The distance in `x` and what colours the surface in `yzw`, as the engine's shader works them out.
    private func measured(_ f: Formula, _ device: MTLDevice, as call: String? = nil, at points: [SIMD3<Float>] = Self.points) throws -> [SIMD4<Float>] {
        let call = call ?? "float4(\(f.function)(at[i].xyz, v), \(f.orbit.map { "\($0)(at[i].xyz, v, 64)" } ?? "float3(0)"))"
        let source = "#include <metal_stdlib>\nusing namespace metal;\n\(f.prelude)\n\(f.source)\n" + """
        kernel void measure(device const float4* at [[buffer(0)]], constant float* v [[buffer(1)]], device float4* out [[buffer(2)]], uint i [[thread_position_in_grid]]) {
            out[i] = \(call);
        }
        """
        let pipeline = try device.makeComputePipelineState(function: #require(device.makeLibrary(source: source, options: nil).makeFunction(name: "measure"))), points = points.map { SIMD4($0, 0) }, n = points.count
        let input = try #require(device.makeBuffer(bytes: points, length: 16 * n)), values = try #require(device.makeBuffer(bytes: f.values, length: 4 * f.values.count)), out = try #require(device.makeBuffer(length: 16 * n))
        let command = try #require(device.makeCommandQueue()?.makeCommandBuffer()), encoder = try #require(command.makeComputeCommandEncoder())
        encoder.setComputePipelineState(pipeline); for (i, b) in [input, values, out].enumerated() { encoder.setBuffer(b, offset: 0, index: i) }
        encoder.dispatchThreads(MTLSize(width: n, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 32, height: 1, depth: 1)); encoder.endEncoding(); command.commit(); command.waitUntilCompleted()
        #expect(command.error == nil)
        return Array(UnsafeBufferPointer(start: out.contents().bindMemory(to: SIMD4<Float>.self, capacity: n), count: n))
    }
    private func formula(_ settings: RenderSettingsSnapshot, _ trial: EngineTrial, _ stepping: FormulaStepping?) throws -> Formula {
        trial.keep(Dictionary(trial.unread(settings).map { ($0.key, trial.read($0)) }) { a, _ in a })
        FormulaStepping.publish(stepping); defer { FormulaStepping.publish(nil) }
        guard case .formula(let f) = try trial.scene(settings, nil, viewer: .zero, head: .unknown).nodes[0].content else { throw CancellationError() }
        return f
    }
    /// Rounding sends a few points another way at an edge, so nearly all have to agree.
    private func agree(_ pairs: [(Double, Double)], within e: Double, _ name: String) {
        let off = pairs.filter { !(abs($0 - $1) <= e * (1 + abs($1))) }
        #expect(off.count <= pairs.count / 50, "\(name): \(off.count) of \(pairs.count) differ, such as \(off.prefix(3))")
    }

    @Test("After the last step it is the engine's own formula, in every scene")
    func whole() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let trial = try EngineTrial(device: device); trial.stepped = FormulaStepping.stepper()
        for (name, scene) in Self.scenes() {
            // The engine's formula knows nothing of the scene's transformations, so here it is met without them.
            var settings = scene; settings.warpSteps = []
            let formula = try formula(settings, trial, nil), own = try measured(formula, device), stepped = try measured(self.formula(settings, trial, FormulaStepping()), device)
            // Where the engine's formula overflows and has no distance, this one has none either.
            agree(zip(stepped, own).filter { !($0.x.isNaN && $1.x.isNaN) }.map { (Double($0.x), Double($1.x)) }, within: 1e-3, "\(name), distance")
            for k in 1..<3 { agree(zip(stepped, own).map { (Double($0[k]), Double($1[k])) }, within: 1e-2, "\(name), colour \(k)") }
            // With them, it is the engine's formula at the place they bring each point to.
            guard !TransformSteps(scene.warpSteps).steps.isEmpty else { continue }
            let all = try self.formula(scene, trial, FormulaStepping()), brought = try measured(all, device, as: "\(all.function)_carried(at[i].xyz, v)").map { SIMD3($0.x, $0.y, $0.z) }
            let there = try measured(formula, device, at: brought), here = try measured(all, device)
            for k in 1..<3 { agree(zip(here, there).map { (Double($0[k]), Double($1[k])) }, within: 1e-2, "\(name) behind its transformations, colour \(k)") }
        }
    }

    @Test("Partway through, and from every other shape, the picture and the graphs agree")
    func partway() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let trial = try EngineTrial(device: device); trial.stepped = FormulaStepping.stepper()
        for type in Self.types {
            let settings = Self.settings(type), steps = try #require(SteppedFormula(settings))
            for (place, seed) in [(0.0, FormulaSeed.own), (0.35, .own), (1, .own), (1.4, .own), (Double(steps.kinds.count) + 0.3, .own), (2.3, .own)] + FormulaSeed.allCases.map({ (3.0, $0) }) {
                var stepping = FormulaStepping(); stepping.place = place; stepping.seed = seed
                let drawn = try measured(formula(settings, trial, stepping), device)
                let told = Self.points.map { p in steps.distance(steps.point(SIMD3<Double>(p), after: place), after: place, seed: seed) }
                agree(zip(drawn, told).map { (Double($0.x), $1) }, within: 4e-3, "\(type) at \(place) from \(seed)")
            }
        }
    }

    @Test("The math on the cards is what the steps do")
    func math() throws {
        for (name, settings) in Self.scenes() {
            let steps = try #require(SteppedFormula(settings))
            for from in Self.points.prefix(20) {
                var z = steps.point(SIMD3<Double>(from), after: 0)
                for i in 0..<min(steps.count, steps.lead + 2 * steps.kinds.count) {
                    var after = z; steps.take(i, 1, &after); if after.isDone { break }
                    // The scene's own transformations come first. They have cards of their own, see transformations().
                    guard let kind = steps.kind(i) else { z = after; continue }
                    for card in steps.cards(kind, before: z) {
                        for line in card.sums.lines(z) {
                            let amount = try #require(line.amount, "\(name), \(card.title): \(line.letters)"), to: [Double]
                            switch line.name {
                            case "p′": to = [after.q.x, after.q.y, after.q.z]
                            case "q′": to = [after.q.x, after.q.y, after.q.z, after.q.w]
                            case "x′": to = [after.q.x]
                            case "y′": to = [after.q.y]
                            case "z′": to = [after.q.z]
                            case "w′": to = [after.w]
                            default: continue
                            }
                            let isClose = zip(amount.numbers, to).allSatisfy { (shown: Double, real: Double) -> Bool in abs(shown - real) <= 1e-3 * (1 + abs(real)) }
                            #expect(amount.numbers.count == to.count && isClose, "\(name), \(card.title): \(line.letters) is \(amount), not \(to)")
                        }
                    }
                    z = after
                    let place = Double(i + 1), last = steps.startCard(z, after: place, seed: .own).sums.lines(z).last?.amount, distance = steps.distance(z, after: place) * z.stretch   // the card reckons without them, and says so
                    if case .number(let d)? = last { #expect(abs(d - distance) <= 1e-3 * (1 + abs(distance)), "\(name), distance \(d), not \(distance)") } else { Issue.record("\(name) has no distance") }
                }
            }
        }
    }

    @Test("Math is written the way it is read")
    func writing() {
        #expect(StepMath("2*clamp(p,-Limit,Limit)-p").value(["p": .list([1.5, 0, -3]), "Limit": .number(1)]) == .list([0.5, 0, 1]))
        func plain(_ s: String) -> String { StepMath.unmarked(s) }
        #expect(plain(StepMath("(r-1)/w").text()) == "(r − 1) / w"); #expect(plain(StepMath("r^(n-1)*w").text()) == "r⟨n − 1⟩ · w"); #expect(plain(StepMath("a-b").text(["a": .number(1), "b": .number(-2)])) == "1 − (−2)")
        #expect(String("x⟨2⟩ + 1".math(.red).characters) == "x2 + 1")
    }

    @Test("Every place is a whole number that a Float holds")
    func places() throws {
        var steps = try #require(SteppedFormula(Self.settings(.kleinian))); steps.passes = 50
        for seed in FormulaSeed.allCases {
            for place in [0, 1.5, 77.7, Double(steps.count)] { let code = steps.code(at: place, seed: seed); #expect(code < 1 << 24 && Int(Float(code)) == code && code / SteppedFormula.seedUnit == seed.rawValue) }
        }
        #expect(5 * 50 * SteppedFormula.placesInStep < SteppedFormula.seedUnit)
    }

    @Test("Play, pause and single steps")
    func playback() async throws {
        let steps = try #require(SteppedFormula(Self.settings(.menger))), mode = FormulaStepsMode.shared; defer { mode.stop() }
        #expect(FormulaStepping.current == nil)
        mode.start { steps }; #expect(FormulaStepsMode.coversScene == (FormulaStepping.current == nil)); mode.isOutside = false; #expect(mode.position == Double(steps.count) && FormulaStepping.current?.position(of: steps) == Double(steps.count))
        mode.back(); #expect(mode.position == Double(steps.count - 1)); mode.go(to: 0.4); mode.next(); #expect(mode.position == 1); mode.go(to: 0.4); mode.back(); #expect(mode.position == 0)
        mode.speed = .fast; mode.play(); try await Task.sleep(for: .milliseconds(400)); mode.pause()
        #expect(mode.position > 0.2 && !mode.isPlaying && FormulaStepping.current?.position() == mode.position)
        mode.go(to: Double(steps.count)); mode.recount(from: steps.count, to: steps.count); #expect(mode.position == Double(steps.count))
        mode.stop(); #expect(FormulaStepping.current == nil && !mode.isOn); mode.speed = .normal
    }

    private func drawn(_ look: StepLook, _ side: Int, _ queue: MTLCommandQueue) throws -> [UInt8] {
        let about = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: side, height: side, mipmapped: false); about.usage = [.renderTarget]; about.storageMode = .shared
        let texture = try #require(queue.device.makeTexture(descriptor: about)), pass = MTLRenderPassDescriptor(), command = try #require(queue.makeCommandBuffer())
        pass.colorAttachments[0].texture = texture; pass.colorAttachments[0].loadAction = .clear; pass.colorAttachments[0].storeAction = .store
        StepPainter.shared.draw(look, into: pass, to: command); command.commit(); command.waitUntilCompleted(); #expect(command.error == nil)
        var bytes = [UInt8](repeating: 0, count: side * side * 4); texture.getBytes(&bytes, bytesPerRow: side * 4, from: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0); return bytes
    }

    private func isAllInside(_ steps: SteppedFormula, _ place: Double, _ view: StepLook.View, _ room: Double) -> Bool {
        guard case .cut(let k, let through) = view else { return false }; let c = StepLook.cuts[k]
        return (0..<400).allSatisfy { i in
            var v = through; v[c.x] = (Double(i % 20) / 9.5 - 1) * StepLook.wide * room; v[c.y] = (Double(i / 20) / 9.5 - 1) * StepLook.wide * room
            return steps.distance(steps.point(v, after: place), after: place) < 0
        }
    }

    /// The page's own pictures. To look at them with one's own eyes, set STEP_PICTURES to a folder.
    @Test("The page draws every formula at every place, from outside and cut")
    func pictures() async throws {
        let painter = StepPainter.shared; guard let device = painter.device else { return }
        let side = 320, folder = ProcessInfo.processInfo.environment["STEP_PICTURES"], queue = try #require(device.makeCommandQueue())
        for type in Self.types {
            #expect(await painter.prepare(try #require(SteppedFormula(Self.settings(type)))), "\(type)")
            let steps = FormulaStepsMode.shared.limited(try #require(SteppedFormula(Self.settings(type))), true), room = steps.room(seed: .own), n = Double(steps.kinds.count)
            for place in [0, 0.35, 1, 2, n, 2 * n, Double(steps.count)] {
                for view in [StepLook.View.solid(StepCamera()), .cut(0, through: .zero), .cut(1, through: .zero), .cut(2, through: .zero)] {
                    let bytes = try drawn(StepLook(steps: steps, position: place, seed: .own, room: room, view: view, size: CGSize(width: side, height: side)), side, queue), colours = Set(bytes).count
                    // Halfway through a mirror a whole cut can be inside the shape, and then it is one colour.
                    #expect(colours > 20 || colours > 2 && isAllInside(steps, place, view, room), "\(type) at \(place), \(view)")
                    if let folder { let name = if case .cut(let k, _) = view { "cut\(k)" } else { "solid" }; try Data(bytes).write(to: URL(fileURLWithPath: folder).appending(path: "\(type)-\(place)-\(name).bgra")) }
                }
            }
        }
    }

    @Test("A wall or the sphere lands where it is dragged")
    func dragging() throws {
        for type in Self.types {
            var steps = try #require(SteppedFormula(Self.settings(type))); guard steps.ball != nil else { continue }
            for (i, x) in steps.moved(ball: 0.8) { steps.p[i] = x }; #expect(abs((steps.ball ?? 0) - 0.8) < 1e-9)
            for axis in 0..<3 { for isHigh in [false, true] { for (i, x) in steps.moved(wall: axis, isHigh, to: isHigh ? 1.3 : -1.1) { steps.p[i] = x }; #expect(abs(steps.wall(axis, isHigh) - (isHigh ? 1.3 : -1.1)) < 1e-9) } }
        }
    }

    @Test("The math on a transformation's card is what the shader does")
    func transformations() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let input = TransformGroupGrid.input
        for kind in [SpaceWarpKind.mirror, .boxFold, .planeFold, .mengerFold, .offsetFold, .sphereFold, .inversion, .scale, .translate, .tiling, .mandelboxStep] {
            for (amount, option) in [(Float(1), Float(0)), (0.6, 0), (1, 1), (0.6, 1)] {
                var op = SpaceWarpOpValue(kind: kind)
                if kind.mixesByStrength { op.strength = amount }
                if kind.toggle != nil { op.p2 = option }
                // Coarse cells, so that the grid has points on both sides of a wall.
                if kind == .boxFold || kind == .tiling { op.p1 = 0.7 }
                let grid = try #require(await TransformGroupPreviewRenderer.shared.grid(for: .single(op), cacheable: false))
                var pairs: [(Double, Double)] = []
                for i in stride(from: 0, to: input.count, by: 13) {
                    let last = try #require(op.mathCards(SIMD3<Double>(input[i])).last), line = try #require(last.card.sums.lines(last.point).last), after = SIMD3<Double>(grid.result[i])
                    switch try #require(line.amount) {
                    case .number(let x): pairs.append((x, after.x))
                    case .list(let v): pairs += (0..<3).map { (v[$0], after[$0]) }
                    }
                }
                agree(pairs, within: 1e-3, "\(kind), amount \(op.strength), option \(op.p2)")
            }
        }
    }

    // MARK: - The scene's own transformations

    private static func op(_ kind: SpaceWarpKind, _ change: (inout SpaceWarpOpValue) -> Void = { _ in }) -> SpaceWarpOpValue { var op = SpaceWarpOpValue(kind: kind); change(&op); return op }
    private static func group(_ ops: [SpaceWarpOpValue], _ rounds: Int, _ mode: SpaceWarpGroupMode = .repeatOutput) -> [SpaceWarpOpValue] {
        let id = UUID(); return ops.map { var op = $0; op.groupID = id; op.groupIterations = rounds; op.groupMode = mode; return op }
    }
    private typealias Stack = (String, [SpaceWarpOpValue])
    private static let alone: [Stack] = SpaceWarpKind.allCases.map { (kind: SpaceWarpKind) -> Stack in ("\(kind)", [op(kind)]) }
    private static let options: [Stack] = SpaceWarpKind.allCases.filter { $0.toggle != nil }.map { (kind: SpaceWarpKind) -> Stack in ("\(kind), option", [op(kind) { $0.p2 = 1 }]) }
    private static let mixed: [Stack] = [
        ("coxeter, solid", [op(.coxeter) { $0.p1 = 5; $0.p2 = 3; $0.axis.z = 0.4 }]), ("coxeter, honeycomb", [op(.coxeter) { $0.p1 = 4; $0.p2 = 3; $0.axis.x = 4 }]),
        ("whole Möbius", [.generalMobius(SpaceWarpMobiusValue()), op(.translate) { $0.axis = SIMD3(0.3, -0.2, 0.1) }]),
        ("a few", [op(.twist) { $0.strength = 0.5 }, op(.boxFold) { $0.p1 = 0.7; $0.strength = 0.6 }, op(.scale) { $0.strength = 1.7 }, op(.rotate) { $0.strength = 35 }]),
        ("a Menger sponge", group([op(.mengerFold), op(.scale) { $0.strength = 3 }, op(.translate) { $0.axis = SIMD3(repeating: -2) }, op(.planeFold) { $0.axis = SIMD3(0, 0, 1); $0.p1 = -1 }], 3)),
        ("a Mandelbox", [op(.translate) { $0.axis = SIMD3(0.2, 0, 0) }] + group([op(.boxFold), op(.sphereFold) { $0.p1 = 0.5; $0.p2 = 1 }, op(.scale) { $0.strength = 2 }], 3, .mandelboxRecurrence) + [op(.scale) { $0.strength = 0.5 }]),
        ("steps that add the start", [op(.scale) { $0.strength = 0.8 }, op(.mandelboxStep), op(.mandelbulbStep)] + group([op(.mandelboxStep)], 2)),
    ]
    private static let stacks: [Stack] = alone + options + mixed

    @Test("Transformations bring a point where the scene's shader does, whole and partway")
    func ownSteps() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let formula = try FormulaFile(data: FormulaStepsShader.file(.menger)).formula(), input = TransformGroupGrid.input.enumerated().filter { $0.offset % 5 == 0 }.map(\.element)
        for (name, stack) in Self.stacks {
            let steps = TransformSteps(stack), n = Double(steps.steps.count), all = try #require(SteppedFormula(type: .menger, values: [Float](repeating: 1, count: 16), passes: 2, before: steps)); #expect(n > 0, "\(name)")
            for place in Set([0, 0.3, 1, n - 0.6, n]) {
                let f = TransformStepsShader.wrapped(formula, steps, at: place), drawn = try measured(f, device, as: "\(f.function)_carried(at[i].xyz, v)", at: input)
                let told = input.map { all.point(SIMD3<Double>($0), after: place) }
                for k in 0..<3 { agree(zip(told, drawn).map { ($0.place[k], Double($1[k])) }, within: 3e-3, "\(name) at \(place) of \(n), \(["X", "Y", "Z"][k])") }
                // The shader may move more carefully than the space is stretched, never less so. Two kinds only guess, as in the app.
                if name != "ringWrap", !name.contains("andelbulb"), name != "steps that add the start", place == n { let short = zip(told, drawn).filter { Double($1.w) < 0.98 * $0.stretch }.count; #expect(short <= input.count / 50, "\(name): \(short) stretch more than the shader says") }
                if place == n {
                    let grid = try #require(await TransformGroupPreviewRenderer.shared.grid(for: .stack(stack), cacheable: false)), app = grid.result.enumerated().filter { $0.offset % 5 == 0 }.map(\.element)
                    for k in 0..<3 { agree(zip(drawn, app).map { (Double($0[k]), Double($1[k])) }, within: 3e-3, "\(name) in the app, \(["X", "Y", "Z"][k])") }
                }
            }
        }
    }

    @Test("Plain solids are measured as the scene's shader does")
    func solids() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let file = try FormulaFile(data: FormulaStepsShader.file(.constructionPrimitive))
        for kind in FractalPrimitiveKind.allCases {
            let drawn = try measured(file.formula([0: Float(kind.selector), 1: 0.9, 2: 0.3], iterations: 0), device)
            agree(zip(drawn, Self.points).map { (Double($0.x), SteppedFormula.solid(kind.selector, Double(Float(0.9)), Double(Float(0.3)), SIMD3<Double>($1))) }, within: 1e-3, "\(kind)")
        }
    }

    private static func with(_ stack: [SpaceWarpOpValue], _ settings: RenderSettingsSnapshot) -> RenderSettingsSnapshot { var s = settings; s.warpSteps = stack; return s }

    @Test("Transformations play first and the formula after them, for one distance")
    func sequence() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let trial = try EngineTrial(device: device); trial.stepped = FormulaStepping.stepper()
        let stack = [Self.op(.rotate) { $0.strength = 30 }, Self.op(.boxFold) { $0.p1 = 1.1 }, Self.op(.scale) { $0.strength = 1.4 }]
        for type in Self.types + [.constructionPrimitive] {
            let settings = Self.with(stack, Self.settings(type)), steps = try #require(SteppedFormula(settings), "\(type)"); #expect(steps.lead == 3)
            #expect(steps.words(at: 0).title == SpaceWarpKind.rotate.displayName && steps.transformation(2)?.kind == .scale && steps.kind(2) == nil)
            if type != .constructionPrimitive { #expect(steps.transformation(3) == nil && steps.inPass(3) == 0) }
            for place in [0, 0.4, 1, 2.3, 3, 3.4, Double(steps.count)] where place <= Double(steps.count) {
                var stepping = FormulaStepping(); stepping.place = place
                let drawn = try measured(formula(settings, trial, stepping), device), told = Self.points.map { steps.distance(steps.point(SIMD3<Double>($0), after: place), after: place) }
                agree(zip(drawn, told).map { (Double($0.x), $1) }, within: 6e-3, "\(type) at \(place)")
            }
        }
        #expect(SteppedFormula(Self.settings(.constructionPrimitive)) == nil)
    }

    @Test("The page draws scenes with transformations")
    func ownPictures() async throws {
        let painter = StepPainter.shared; guard let device = painter.device else { return }
        let side = 320, folder = ProcessInfo.processInfo.environment["STEP_PICTURES"], queue = try #require(device.makeCommandQueue())
        let stack = [Self.op(.twist) { $0.strength = 0.4 }, Self.op(.kaleidoscope), Self.op(.translate) { $0.axis = SIMD3(-0.6, 0, 0) }]
        for (name, type, stack) in [("kleinian", FractalModelType.kleinian, stack), ("solid", .constructionPrimitive, stack)] + Self.stacks.suffix(3).map({ ($0.0, .constructionPrimitive, $0.1) }) {
            let steps = FormulaStepsMode.shared.limited(try #require(SteppedFormula(Self.with(stack, Self.settings(type)))), true), room = steps.room(seed: .own); #expect(await painter.prepare(steps), "\(name)")
            for place in [0, 0.5, Double(steps.lead), Double(steps.count)] {
                for view in [StepLook.View.solid(StepCamera()), .cut(1, through: .zero)] {
                    let bytes = try drawn(StepLook(steps: steps, position: place, seed: .own, room: room, view: view, size: CGSize(width: side, height: side)), side, queue)
                    #expect(Set(bytes).count > 20 || isAllInside(steps, place, view, room), "\(name) at \(place), \(view)")
                    if let folder { let shot = if case .cut = view { "cut" } else { "solid" }; try Data(bytes).write(to: URL(fileURLWithPath: folder).appending(path: "own-\(name)-\(place)-\(shot).bgra")) }
                }
            }
        }
    }

    @Test("A card shows the point as the transformations above leave it")
    func arriving() {
        let move = Self.op(.translate) { $0.axis = SIMD3(1, 0, 0) }, grow = Self.op(.scale) { $0.strength = 2 }, off = Self.op(.scale) { $0.strength = 5; $0.isEnabled = false }, step = Self.op(.mandelboxStep)
        let stack = [move, off, grow] + Self.group([step], 2), from = SIMD3(0.5, 0.25, 0)
        func at(_ op: SpaceWarpOpValue) -> SIMD3<Double> { TransformSteps.arriving(at: op.id, in: stack, from: from).place }
        #expect(at(move) == from && at(off) == SIMD3(1.5, 0.25, 0) && at(grow) == SIMD3(1.5, 0.25, 0) && at(step) == SIMD3(3, 0.5, 0))
        #expect(TransformSteps.arriving(at: step.id, in: stack, from: from).start == SIMD3(3, 0.5, 0) && TransformSteps(stack).steps.count == 4)
    }
}
