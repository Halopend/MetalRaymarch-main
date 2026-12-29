import MetalKit
import SwiftUI
import VerifiedEngine
import simd

/// Where the shape is looked at from, in the formula's own space. Its Z is up.
struct StepCamera: Equatable {
    var yaw = 0.7, pitch = 0.38, far = 10.0
    static let lens = tan(Double.pi / 7)

    /// The eye, and which ways are right, up and back.
    func eye(_ room: Double) -> (at: SIMD3<Double>, right: SIMD3<Double>, up: SIMD3<Double>, back: SIMD3<Double>) {
        let c = cos(pitch), back = SIMD3(c * sin(yaw), -c * cos(yaw), sin(pitch)), right = SIMD3(cos(yaw), sin(yaw), 0)
        return (back * far * room / 2.8, right, simd_cross(back, right), back)
    }
}

/// Everything a picture shows. It is drawn anew when any of it changes.
struct StepLook: Equatable {
    enum View: Equatable { case solid(StepCamera), cut(Int, through: SIMD3<Double>) }
    /// Which ways are across and up in each flat cut, and which way it cuts.
    static let cuts = [SIMD3(0, 1, 2), SIMD3(0, 2, 1), SIMD3(1, 2, 0)]
    /// Half the width of a flat cut, by the size of the room.
    static let wide = 1.214

    var steps: SteppedFormula, position: Double, seed: FormulaSeed, room: Double, view: View, size: CGSize

    /// The same numbers as `Look` in FormulaStepsShader.pictures.
    fileprivate var numbers: [SIMD4<Float>] {
        func four(_ v: SIMD3<Double>) -> SIMD4<Float> { SIMD4(SIMD3<Float>(v), 0) }
        func axis(_ k: Int) -> SIMD3<Double> { var v = SIMD3<Double>.zero; v[k] = 1; return v }
        var all = [SIMD4<Float>](repeating: .zero, count: 9)
        switch view {
        case .solid(let camera): let e = camera.eye(room); all[0] = four(e.at); all[1] = four(e.right); all[2] = four(e.up); all[3] = four(e.back)
        case .cut(let n, let point): let c = Self.cuts[n]; all[4] = four(axis(c.z) * point[c.z]); all[5] = four(axis(c.x)); all[6] = four(axis(c.y))
        }
        all[7] = SIMD4(Float(size.width), Float(size.height), Float(room), Float(Self.wide * room))
        all[8] = SIMD4(Float(StepCamera.lens), steps.isExact(at: position, seed: seed) ? 1 : 0.6, 0, 0)
        return all
    }
}

/// Draws the pictures of the page, with the same shader for the formula as the scene's.
@MainActor final class StepPainter {
    static let shared = StepPainter()
    let device = MTLCreateSystemDefaultDevice()
    private lazy var queue = device?.makeCommandQueue()
    private struct Kit { let file: FormulaFile, solid, cut: MTLRenderPipelineState }
    /// What a program is made for: a formula, and the kinds of transformations before it.
    struct Program: Hashable { let type: FractalModelType, kinds: Int32 }
    private var kits: [Program: Kit] = [:], building: [Program: Task<Void, Never>] = [:]

    /// Compiles what a scene's pictures take, once. False when that does not work.
    func prepare(_ steps: SteppedFormula) async -> Bool {
        let program = steps.program
        if kits[program] != nil { return true }
        if building[program] == nil {
            building[program] = Task {
                do { kits[program] = try await Self.kit(steps, device) } catch { print("Step by Step has no picture: \(error)") }
            }
        }
        await building[program]?.value; return kits[program] != nil
    }
    private nonisolated static func kit(_ steps: SteppedFormula, _ device: MTLDevice?) async throws -> Kit {
        guard let device else { throw CancellationError() }
        let file = try FormulaFile(data: FormulaStepsShader.file(steps.type)), own = file.formula(), f = TransformStepsShader.wrapped(own, steps.before, at: 0)
        let library = try await device.makeLibrary(source: FormulaStepsShader.pictures(function: own.function, wrapper: steps.lead == 0 ? nil : f.function, prelude: f.prelude, source: f.source), options: nil)
        func pipeline(_ name: String) throws -> MTLRenderPipelineState {
            let about = MTLRenderPipelineDescriptor(); about.vertexFunction = library.makeFunction(name: "corner"); about.fragmentFunction = library.makeFunction(name: name)
            about.colorAttachments[0].pixelFormat = .bgra8Unorm; return try device.makeRenderPipelineState(descriptor: about)
        }
        return Kit(file: file, solid: try pipeline("solid"), cut: try pipeline("cut"))
    }

    func draw(_ look: StepLook, into pass: MTLRenderPassDescriptor, to command: MTLCommandBuffer) {
        guard let kit = kits[look.steps.program], let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        let steps = look.steps, turn = steps.turn.map { simd_quatf(vector: SIMD4<Float>(simd_quatd($0).vector)) }
        let formula = kit.file.formula(Dictionary(uniqueKeysWithValues: steps.p.enumerated().map { ($0, Float($1)) }), iterations: steps.code(at: look.position, seed: look.seed), turn: turn)
        let values = TransformStepsShader.wrapped(formula, steps.before, at: look.position).values, numbers = look.numbers
        if case .solid = look.view { encoder.setRenderPipelineState(kit.solid) } else { encoder.setRenderPipelineState(kit.cut) }
        encoder.setFragmentBytes(values, length: 4 * values.count, index: 0); encoder.setFragmentBytes(numbers, length: 16 * numbers.count, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3); encoder.endEncoding()
    }
    func draw(_ look: StepLook, in view: MTKView) {
        guard kits[look.steps.program] != nil, let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable, let command = queue?.makeCommandBuffer() else { return }
        draw(look, into: pass, to: command); command.commit()
        // Together with the page's own layout, so that a new size and the lines over the picture come at the same moment.
        command.waitUntilScheduled(); drawable.present()
    }
}

extension SteppedFormula { var program: StepPainter.Program { .init(type: type, kinds: before.kinds) } }

#if os(macOS)
private typealias PlatformViewRepresentable = NSViewRepresentable
#else
private typealias PlatformViewRepresentable = UIViewRepresentable
#endif

private struct StepMetalView: PlatformViewRepresentable {
    var look: StepLook

    final class Coordinator: NSObject, MTKViewDelegate {
        var look: StepLook
        init(_ look: StepLook) { self.look = look }
        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
        func draw(in view: MTKView) { StepPainter.shared.draw(look, in: view) }
    }
    func makeCoordinator() -> Coordinator { Coordinator(look) }
    @MainActor private func make(_ context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: StepPainter.shared.device)
        view.colorPixelFormat = .bgra8Unorm; view.presentsWithTransaction = true; view.isPaused = true; view.enableSetNeedsDisplay = false; view.autoResizeDrawable = false
        view.clearColor = MTLClearColor(red: 0.1, green: 0.11, blue: 0.13, alpha: 1); view.delegate = context.coordinator
        #if !os(visionOS)
        // Debug builds show Metal's frame rate over every layer. Here it would hide the picture, and macOS 27.3 crashes in it.
        (view.layer as? CAMetalLayer)?.developerHUDProperties = ["mode": "disabled"]
        #endif
        return view
    }
    @MainActor private func update(_ view: MTKView, _ context: Context) {
        context.coordinator.look = look
        guard look.size.width >= 2, look.size.height >= 2 else { return }
        if view.drawableSize != look.size { view.drawableSize = look.size }
        view.draw()
    }
    #if os(macOS)
    func makeNSView(context: Context) -> MTKView { make(context) }
    func updateNSView(_ view: MTKView, context: Context) { update(view, context) }
    #else
    func makeUIView(context: Context) -> MTKView { make(context) }
    func updateUIView(_ view: MTKView, context: Context) { update(view, context) }
    #endif
}

/// A picture that is coarser while it moves, and sharp as soon as it rests.
struct StepPicture: View {
    var look: StepLook
    var isMoving: Bool
    @Environment(\.displayScale) private var scale
    /// Nil while it compiles.
    @State private var isReady: Bool?
    @State private var isSharp = true

    var body: some View {
        GeometryReader { box in
            let share = scale * (isMoving || !isSharp ? 0.5 : 1)
            ZStack {
                Color(red: 0.1, green: 0.11, blue: 0.13)
                if isReady == true { StepMetalView(look: sized(CGSize(width: (box.size.width * share).rounded(), height: (box.size.height * share).rounded()))) } else if isReady == false { Text("This picture could not be drawn.").foregroundStyle(.secondary) } else { ProgressView() }
            }
        }
        .allowsHitTesting(false)
        .task(id: look.steps.program) { isReady = nil; isReady = await StepPainter.shared.prepare(look.steps) }
        .task(id: look) { isSharp = false; try? await Task.sleep(for: .milliseconds(150)); if !Task.isCancelled { isSharp = true } }
    }
    private func sized(_ size: CGSize) -> StepLook { var l = look; l.size = size; return l }
}
