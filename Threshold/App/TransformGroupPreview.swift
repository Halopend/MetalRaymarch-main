import SwiftUI
import simd
@preconcurrency import Metal

/// One oblique cross-section through the domain. Vary all three coordinates
/// so a transform along any principal axis can be seen from the initial view.
struct TransformGroupGrid: Sendable {
    static let divisions = 8
    static let samples = 129
    static let radius: Float = 1.6
    static let input: [SIMD3<Float>] = {
        let normal = simd_normalize(SIMD3<Float>(-0.45, 0.32, 1))
        let x = simd_normalize(simd_cross(SIMD3<Float>(0, 1, 0), normal))
        let y = simd_cross(normal, x)
        var points: [SIMD3<Float>] = []
        for (along, across) in [(x, y), (y, x)] {
            for line in 0...divisions {
                let offset = radius * (2 * Float(line) / Float(divisions) - 1)
                let base = normal * 0.12 + across * offset
                for i in 0..<samples {
                    let u = radius * (2 * Float(i) / Float(samples - 1) - 1)
                    points.append(base + along * u)
                }
            }
        }
        return points
    }()

    let result: [SIMD3<Float>]
    let isDense: Bool
    let limit: Double
    let unchanged: Bool
    let collapsedPoint: SIMD3<Float>?

    init?(result: [SIMD3<Float>]) {
        guard result.count == Self.input.count else { return nil }
        // A few points very near an inversion pole can dwarf the rest of
        // the grid. Keep one stable scale for the entire comparison.
        let radii = result.map { simd_length(SIMD3<Double>($0)) }.filter(\.isFinite).sorted()
        guard !radii.isEmpty else { return nil }
        self.result = result
        unchanged = result == Self.input
        collapsedPoint = result.allSatisfy { $0 == result[0] } ? result[0] : nil
        let typical = max(Double(Self.radius), radii[(radii.count - 1) * 98 / 100])
        limit = typical * 1.5
        // Keep the same samples for dense folds, but give the two central
        // lines visual priority when the traces repeatedly cross one another.
        var length = 0.0
        for i in 1..<result.count where i % Self.samples != 0 {
            let d = simd_distance(SIMD3<Double>(result[i - 1]), SIMD3<Double>(result[i]))
            if d.isFinite { length += min(d, typical) }
        }
        isDense = length > Double(Self.divisions + 1) * 8 * typical
    }
}

enum TransformPreviewSource: Hashable, Sendable {
    case stack([SpaceWarpOpValue])
    case sphericalInversion(radius: Float)
    case sphereProjection(radius: Float, blend: Float)

    /// Inspect just this operation, even from inside a repeated group.
    static func single(_ op: SpaceWarpOpValue) -> Self {
        var step = op
        step.groupID = nil
        step.groupIterations = nil
        step.groupMode = nil
        step.groupName = nil
        return .stack([step])
    }
}

/// Animating or orbiting a transform reuses its sampled positions.
/// The active renderer and scene stay independent of this preview.
actor TransformGroupPreviewRenderer {
    static let shared = TransformGroupPreviewRenderer()
    private var cache: [TransformPreviewSource: TransformGroupGrid] = [:]

    private lazy var gpu: (queue: MTLCommandQueue, pipeline: MTLComputePipelineState)? = {
        guard let device = MTLCreateSystemDefaultDevice(),
              let library = MetalLibraryCache.bundledDefaultLibrary(device: device),
              let function = try? library.makeFunction(name: "transformGroupPreview",
                                                       constantValues: MTLFunctionConstantValues()),
              let pipeline = try? device.makeComputePipelineState(function: function),
              let queue = device.makeCommandQueue() else { return nil }
        return (queue, pipeline)
    }()

    func grid(for steps: [SpaceWarpOpValue]) async -> TransformGroupGrid? {
        await grid(for: .stack(steps))
    }

    func grid(for source: TransformPreviewSource, cacheable: Bool = true) async -> TransformGroupGrid? {
        guard !Task.isCancelled else { return nil }
        if let cached = cache[source] { return cached }
        var stack = SpaceWarpStack()
        var space = SIMD3<Float>.zero
        switch source {
        case .stack(let steps):
            guard !steps.isEmpty, steps.count <= Int(kMaxSpaceWarpOps),
                  steps.allSatisfy({ SpaceWarpKind(rawValue: $0.type) != nil }) else { return nil }
            stack = cSpaceWarpStack(from: steps)
            if stack.count == 0 { return TransformGroupGrid(result: TransformGroupGrid.input) }
        case .sphericalInversion(let radius):
            space.x = max(0.2, radius)
        case .sphereProjection(let radius, let blend):
            space.y = max(0.2, radius)
            space.z = min(1, max(0, blend))
        }

        let input = TransformGroupGrid.input
        let bytes = input.count * MemoryLayout<SIMD3<Float>>.stride
        guard let gpu, !Task.isCancelled,
              let points = gpu.queue.device.makeBuffer(bytes: input, length: bytes, options: .storageModeShared),
              let command = gpu.queue.makeCommandBuffer(),
              let encoder = command.makeComputeCommandEncoder() else { return nil }
        encoder.setComputePipelineState(gpu.pipeline)
        encoder.setBytes(&stack, length: MemoryLayout<SpaceWarpStack>.stride, index: 0)
        encoder.setBuffer(points, offset: 0, index: 1)
        encoder.setBytes(&space, length: MemoryLayout<SIMD3<Float>>.stride, index: 2)
        encoder.dispatchThreads(MTLSize(width: input.count, height: 1, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: gpu.pipeline.threadExecutionWidth,
                                                                height: 1, depth: 1))
        encoder.endEncoding()
        let completed = await withCheckedContinuation { continuation in
            command.addCompletedHandler { continuation.resume(returning: $0.status == .completed) }
            command.commit()
        }
        guard completed, !Task.isCancelled else { return nil }
        let values = points.contents().bindMemory(to: SIMD3<Float>.self, capacity: input.count)
        let output = Array(UnsafeBufferPointer(start: values, count: input.count))
        guard let grid = TransformGroupGrid(result: output) else { return nil }
        if cacheable {
            if cache.count >= 64 { cache.removeAll(keepingCapacity: true) }
            cache[source] = grid
        }
        return grid
    }
}

/// Keep continuous slider changes local to these small views. The parent
/// editor observes only structural changes, including reorders.
struct LiveTransformThumbnail: View {
    let cache: ControlStateStore
    let id: UUID

    var body: some View {
        let _ = cache.spaceWarpPreviewRevision
        if let op = cache.spaceWarpStack.first(where: { $0.id == id }) {
            TransformThumbnail(title: op.kind.displayName, source: .single(op), side: 44, live: true)
                .opacity(op.isEnabled ? 1 : 0.55)
        }
    }
}

struct TransformThumbnail: View {
    let title: String
    let source: TransformPreviewSource
    var side: CGFloat = 72
    var live = false
    @State private var lastRender = 0.0
    @State private var grid: TransformGroupGrid?
    @State private var failed = false
    @State private var expanded = false

    var body: some View {
        ZStack {
            if let grid {
                Button { expanded = true } label: {
                    TransformGroupPlot(grid: grid, progress: 1)
                        .overlay(alignment: .bottomTrailing) {
                            if side >= 54 {
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    .font(.system(size: 9, weight: .bold))
                                    .padding(4).background(.black.opacity(0.62), in: Circle())
                                    .foregroundStyle(.white).padding(3)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Preview \(title)")
                .help("Preview the effect of \(title) on a grid")
                .popover(isPresented: $expanded) {
                    TransformDetail(title: title, grid: grid)
                }
            } else if failed {
                Image(systemName: "square.dashed")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Preview unavailable")
                    .help("Preview unavailable")
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(width: side, height: side)
        .task(id: source) {
            // Coalesce drag samples, preserving the most recent position.
            if live {
                let delay = lastRender + 1.0 / 15 - CACurrentMediaTime()
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                guard !Task.isCancelled else { return }
                lastRender = CACurrentMediaTime()
            }
            let result = await TransformGroupPreviewRenderer.shared.grid(for: source, cacheable: !live)
            guard !Task.isCancelled else { return }
            grid = result
            failed = result == nil
        }
    }
}

private struct TransformGroupPlot: View {
    let grid: TransformGroupGrid
    let progress: Double
    var yaw: Double = 0
    var tilt: Double = 0

    var body: some View {
        Canvas { context, size in
            var projection = GuideProjection(size: size, yaw: 0.4 + yaw, tilt: 0.32 + tilt)
            let large = size.height > 100
            let step = TransformGroupGrid.samples
            let input = TransformGroupGrid.input
            let lines = TransformGroupGrid.divisions + 1
            // Fit both endpoints in screen space, accounting for the camera
            // angle. Scrubbing must never move the camera or the gray grid.
            var reach = Double(TransformGroupGrid.radius)
            for point in grid.result {
                let view = projection.view(SIMD3<Double>(point))
                if view.x.isFinite && view.y.isFinite {
                    reach = max(reach, abs(view.x), abs(view.y))
                }
            }
            for corner in [0, step - 1, step * (lines - 1), step * lines - 1] {
                let view = projection.view(SIMD3<Double>(input[corner]))
                reach = max(reach, abs(view.x), abs(view.y))
            }
            projection.extent = min(grid.limit, reach) * 1.13
            var reference = Path()
            var horizontal = Path(), vertical = Path(), edge = Path(), secondary = Path()
            for line in 0..<(lines * 2) {
                let start = line * step
                reference.move(to: projection.pt(SIMD3<Double>(input[start])))
                reference.addLine(to: projection.pt(SIMD3<Double>(input[start + step - 1])))
                var curve = Path()
                var previous: SIMD3<Double>?
                for index in start..<(start + step) {
                    let source = SIMD3<Double>(input[index])
                    let result = SIMD3<Double>(grid.result[index])
                    guard simd_length_squared(result).isFinite else {
                        previous = nil
                        continue
                    }
                    let current = source + (result - source) * progress
                    guard simd_reduce_max(simd_abs(current)) < projection.extent * 4 else {
                        previous = nil
                        continue
                    }
                    let point = projection.pt(current)
                    // Break across tile seams rather than drawing a chord
                    // from one side of a repeated domain to the other.
                    if let previous, simd_distance(previous, current) < projection.extent * 0.26 {
                        curve.addLine(to: point)
                    } else {
                        curve.move(to: point)
                    }
                    previous = current
                }
                if line == lines - 1 { edge.addPath(curve) }
                else if grid.isDense && line % lines != lines / 2 { secondary.addPath(curve) }
                else if line < lines { horizontal.addPath(curve) }
                else { vertical.addPath(curve) }
            }
            let width: CGFloat = large ? 1.3 : 0.85
            let style = StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
            context.stroke(reference, with: .color(.white.opacity(0.24)), lineWidth: large ? 0.9 : 0.55)
            context.stroke(secondary, with: .color(.cyan.opacity(0.3)), lineWidth: width * 0.65)
            context.stroke(vertical, with: .color(Color(red: 0.54, green: 0.62, blue: 1)), style: style)
            context.stroke(horizontal, with: .color(Color(red: 0.25, green: 0.9, blue: 0.87)), style: style)
            let gold = GraphicsContext.Shading.color(Color(red: 1, green: 0.73, blue: 0.35))
            context.stroke(edge, with: gold, style: StrokeStyle(lineWidth: width * 1.5, lineJoin: .round))
            // A zero scale can collapse every line, leaving no stroke to see.
            if progress == 1, let collapsed = grid.collapsedPoint {
                let p = projection.pt(SIMD3<Double>(collapsed))
                let r: CGFloat = large ? 4 : 2.5
                context.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)),
                             with: gold)
            }
        }
        .background(LinearGradient(colors: [Color(red: 0.1, green: 0.14, blue: 0.24),
                                            Color(red: 0.05, green: 0.06, blue: 0.12)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
        .accessibilityHidden(true)
    }
}

private struct TransformDetail: View {
    let title: String
    let grid: TransformGroupGrid
    @Environment(\.dismiss) private var dismiss
    @Environment(\.menuAdjustmentActions) private var menuActions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var progress = 1.0
    @State private var playing = false
    @State private var turn = CGSize.zero
    @GestureState private var drag = CGSize.zero

    private var caption: String {
        if grid.unchanged { return "The grid is unchanged at these settings." }
        if grid.collapsedPoint != nil { return "The entire grid collapses to the gold point." }
        return "Gray shows the start. Gold follows the top edge. Drag to rotate."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title).font(.headline).lineLimit(2)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            TransformGroupPlot(grid: grid, progress: progress,
                               yaw: (turn.width + drag.width) * 0.012,
                               tilt: (turn.height + drag.height) * 0.012)
                .frame(minHeight: 120, idealHeight: 230, maxHeight: 280)
                .gesture(DragGesture()
                    .updating($drag) { value, current, _ in current = value.translation }
                    .onEnded { value in
                        turn.width += value.translation.width
                        turn.height += value.translation.height
                    })
            Text(caption)
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button {
                    if progress >= 1 { progress = 0 }
                    playing.toggle()
                } label: {
                    Image(systemName: playing ? "pause.fill" : "play.fill").frame(width: 16)
                }
                .accessibilityLabel(playing ? "Pause" : "Play transformation")
                Text("Start")
                Slider(value: Binding(get: { progress }, set: { playing = false; progress = $0 }))
                    .accessibilityLabel("Grid deformation")
                Text("Result")
            }
            .font(.caption)
            .disabled(grid.unchanged)
        }
        .padding(18)
        #if os(macOS) || os(visionOS)
        .frame(width: 380, height: 370)
        #else
        .presentationDetents([.medium, .large])
        #endif
        .onAppear {
            menuActions.begin()
            if !reduceMotion && !grid.unchanged {
                progress = 0
                playing = true
            }
        }
        .onDisappear { menuActions.end() }
        .task(id: playing) {
            guard playing else { return }
            let start = CACurrentMediaTime()
            let initial = progress
            while !Task.isCancelled {
                progress = min(1, initial + (CACurrentMediaTime() - start) / 2.5)
                if progress >= 1 {
                    playing = false
                    return
                }
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }
}
