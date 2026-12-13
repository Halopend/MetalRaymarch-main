import SwiftUI
#if os(iOS)
import UIKit
#endif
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

/// Keep selection outside lazy rows. Ordering and slider changes must not
/// change which operation owns the open preview.
enum TransformPreviewID: Hashable {
    case operation(UUID)
    case system(TransformSpaceSystem)
    case catalog(SpaceWarpKind)
    case saved(UUID)
}

@Observable @MainActor
final class TransformPreviewSelection {
    private(set) var active: TransformPreviewID?
    private(set) var grid: TransformGroupGrid?

    func toggle(_ id: TransformPreviewID, grid: TransformGroupGrid) {
        if active == id {
            close()
        } else {
            self.grid = grid
            active = id
        }
    }

    func update(_ id: TransformPreviewID, grid: TransformGroupGrid?) {
        guard active == id else { return }
        if let grid { self.grid = grid } else { close() }
    }

    func close() {
        active = nil
        grid = nil
    }
}

private struct TransformScrollKey: EnvironmentKey {
    static var defaultValue: ScrollViewProxy? { nil }
}

private extension EnvironmentValues {
    var transformScroll: ScrollViewProxy? {
        get { self[TransformScrollKey.self] }
        set { self[TransformScrollKey.self] = newValue }
    }
}

/// Keep the clicked row in view. Scrolling belongs to the enclosing list,
/// not to the grid, and is requested only on an explicit change of selection.
struct TransformPreviewScroll<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                content().environment(\.transformScroll, proxy)
            }
        }
    }
}

/// Keep continuous slider changes local to these small views. The parent
/// editor observes only structural changes, including reorders.
struct LiveTransformThumbnail: View {
    let cache: ControlStateStore
    let id: UUID
    let selection: TransformPreviewSelection

    var body: some View {
        let _ = cache.spaceWarpPreviewRevision
        if let op = cache.spaceWarpStack.first(where: { $0.id == id }) {
            TransformThumbnail(id: .operation(id), selection: selection, title: op.kind.displayName,
                               source: .single(op), side: 44, live: true)
                .opacity(op.isEnabled ? 1 : 0.55)
        }
    }
}

struct TransformThumbnail: View {
    let id: TransformPreviewID
    let selection: TransformPreviewSelection
    let title: String
    let source: TransformPreviewSource
    var side: CGFloat = 72
    var live = false
    @State private var lastRender = 0.0
    @State private var grid: TransformGroupGrid?
    @State private var failed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.transformScroll) private var scroll
    @State private var hovering = false

    var body: some View {
        let expanded = selection.active == id
        ZStack {
            if let grid {
                Button {
                    let animation: Animation? = reduceMotion ? nil : .easeInOut(duration: 0.17)
                    withAnimation(animation) {
                        selection.toggle(id, grid: grid)
                    } completion: {
                        // The expanded height must be part of the scrollable content.
                        guard selection.active == id else { return }
                        withAnimation(animation) { scroll?.scrollTo(id) }
                    }
                } label: {
                    TransformGroupPlot(grid: grid, progress: 1)
                        .background(TransformPlotBackground())
                        .overlay {
                            if expanded || hovering {
                                RoundedRectangle(cornerRadius: 9)
                                    .strokeBorder(.cyan.opacity(expanded ? 0.95 : 0.65), lineWidth: 1.5)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 9))
                }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
                .accessibilityLabel("Preview \(title)")
                .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                .help(expanded ? "Close preview" : "Preview \(title)")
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
            selection.update(id, grid: result)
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
        .contentShape(Rectangle())
        .accessibilityHidden(true)
    }
}

private struct TransformPlotBackground: View {
    var body: some View {
        LinearGradient(colors: [Color(red: 0.10, green: 0.14, blue: 0.24),
                                Color(red: 0.05, green: 0.06, blue: 0.12)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

struct InlineTransformPreview: View {
    let id: TransformPreviewID
    let selection: TransformPreviewSelection

    var body: some View {
        if selection.active == id, let grid = selection.grid {
            TransformDetail(grid: grid, close: selection.close)
                .id(id)
                .transition(.opacity)
        }
    }
}

private struct PreviewButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        #if os(macOS)
        let minimum: CGFloat = 24
        #else
        let minimum: CGFloat = 44
        #endif
        configuration.label
            .frame(minWidth: minimum, minHeight: minimum)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.5 : 1)
    }
}

private struct TransformDetail: View {
    let grid: TransformGroupGrid
    let close: () -> Void
    @Environment(\.menuAdjustmentActions) private var menuActions
    @Environment(\.parameterSliderPreview) private var sliderFocus
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var focusID = UUID()
    @State private var progress = 1.0
    @State private var playing = false
    @State private var turn = CGSize.zero
    @GestureState private var drag = CGSize.zero
    @State private var scrubbing = false
    @State private var holding = false

    private var plot: some View {
        TransformGroupPlot(grid: grid, progress: progress,
                           yaw: (turn.width + drag.width) * 0.012,
                           tilt: (turn.height + drag.height) * 0.012)
            .frame(maxWidth: .infinity)
            .aspectRatio(1.55, contentMode: .fit)
            .frame(maxWidth: .infinity, maxHeight: 210)
            .clipped()
            .contentShape(Rectangle())
            #if os(iOS)
            .gesture(PreviewOrbit { delta in
                turn.width += delta.width
                turn.height += delta.height
            })
            #else
            .gesture(DragGesture()
                .updating($drag) { value, current, _ in current = value.translation }
                .onEnded { value in
                    turn.width += value.translation.width
                    turn.height += value.translation.height
                })
            #endif
            .help("Drag to rotate the grid")
    }

    var body: some View {
        let adjusting = sliderFocus?.isAdjusting == true
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if grid.unchanged {
                    Text("Grid unchanged")
                } else if grid.collapsedPoint != nil {
                    Text("Grid collapses to one point")
                } else {
                    legend("Original", .white.opacity(0.5))
                    legend("Top edge", .orange)
                }
                Spacer(minLength: 0)
                if turn != .zero {
                    Button { turn = .zero } label: {
                        Image(systemName: "arrow.counterclockwise")
                    }
                    .accessibilityLabel("Reset preview angle")
                    .help("Reset preview angle")
                }
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.17)) { close() }
                } label: {
                    Image(systemName: "xmark").fontWeight(.semibold)
                }
                .accessibilityLabel("Close preview")
                .help("Close preview")
            }
            .font(.caption)
            .foregroundStyle(.white.opacity(0.82))
            .padding(.leading, 10)
            .padding(.trailing, 5)
            .padding(.top, 3)
            plot
            playback.disabled(grid.unchanged).opacity(grid.unchanged ? 0.4 : 1)
        }
        .buttonStyle(PreviewButtonStyle())
        .padding(.bottom, 5)
        .background(TransformPlotBackground())
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .anchorPreference(key: ParameterSliderBoundsKey.self, value: .bounds) { [focusID] bounds in
            adjusting ? [focusID: bounds] : [:]
        }
        .onAppear {
            sliderFocus?.setCompanion(true, for: focusID)
            if !reduceMotion && !grid.unchanged {
                progress = 0
                playing = true
            }
        }
        .onChange(of: grid.unchanged) { _, unchanged in
            if unchanged { playing = false; progress = 1 }
        }
        .onChange(of: scrubbing || drag != .zero) { _, active in holdMenu(active) }
        .onDisappear {
            sliderFocus?.setCompanion(false, for: focusID)
            holdMenu(false)
        }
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

    private func legend(_ title: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Capsule().fill(color).frame(width: 11, height: 2)
            Text(title)
        }
    }

    private var playback: some View {
        HStack(spacing: 5) {
            Button {
                if progress >= 1 { progress = 0 }
                playing.toggle()
            } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill")
            }
            .accessibilityLabel(playing ? "Pause" : "Play transformation")
            Button("Start") { playing = false; progress = 0 }
            Slider(value: Binding(get: { progress }, set: { playing = false; progress = $0 }),
                   onEditingChanged: { editing in
                scrubbing = editing
                if editing { playing = false }
            })
            .tint(.cyan)
            .accessibilityLabel("Grid deformation")
            Button("Result") { playing = false; progress = 1 }
        }
        .font(.caption)
        .foregroundStyle(.white)
        .padding(.leading, 5)
        .padding(.trailing, 10)
    }

    private func holdMenu(_ active: Bool) {
        guard holding != active else { return }
        holding = active
        if active { menuActions.begin() } else { menuActions.end() }
    }
}

#if os(iOS)
/// Let vertical swipes scroll the list. Once a horizontal drag starts,
/// both axes remain available for rotating the grid.
private struct PreviewOrbit: UIGestureRecognizerRepresentable {
    let move: (CGSize) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let pan = gesture as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y)
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let d = pan.translation(in: pan.view)
        move(CGSize(width: d.x, height: d.y))
        pan.setTranslation(.zero, in: pan.view)
    }
}
#endif
