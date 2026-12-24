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
        .stack([ungrouped(op)])
    }

    /// Inspect the saved mapping of a bypassed group. Child switches still apply.
    static func configuredGroup(_ steps: [SpaceWarpOpValue]) -> Self {
        var configured = steps
        for index in configured.indices { configured[index].groupEnabled = nil }
        return .stack(configured)
    }

    fileprivate static func ungrouped(_ op: SpaceWarpOpValue) -> SpaceWarpOpValue {
        var step = op
        step.groupID = nil
        step.groupEnabled = nil
        step.groupIterations = nil
        step.groupMode = nil
        step.groupName = nil
        return step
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
            guard !steps.isEmpty, steps.packedSlotTotal <= Int(kMaxSpaceWarpOps),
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
        let stride = MemoryLayout<SIMD3<Float>>.stride
        guard let gpu, !Task.isCancelled else { return nil }
        // Whole threadgroups only: the iOS Simulator's Metal device rejects
        // `dispatchThreads` with a partial group. Pad the buffer so the
        // overshoot threads write to slack that is never read back.
        let groupWidth = gpu.pipeline.threadExecutionWidth
        let groupCount = (input.count + groupWidth - 1) / groupWidth
        guard let points = gpu.queue.device.makeBuffer(length: groupCount * groupWidth * stride,
                                                       options: .storageModeShared),
              let command = gpu.queue.makeCommandBuffer(),
              let encoder = command.makeComputeCommandEncoder() else { return nil }
        points.contents().copyMemory(from: input, byteCount: input.count * stride)
        encoder.setComputePipelineState(gpu.pipeline)
        encoder.setBytes(&stack, length: MemoryLayout<SpaceWarpStack>.stride, index: 0)
        encoder.setBuffer(points, offset: 0, index: 1)
        encoder.setBytes(&space, length: MemoryLayout<SIMD3<Float>>.stride, index: 2)
        encoder.dispatchThreadgroups(MTLSize(width: groupCount, height: 1, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: groupWidth, height: 1, depth: 1))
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
    case groupStep(UUID)
    case groupResult(UUID)
    case system(TransformSpaceSystem)
    case catalog(SpaceWarpKind)
    case saved(UUID)
}

/// Each thumbnail shows the grid up to that point in the first pass.
/// Repeating a partial group would feed the wrong coordinates to its next step.
struct TransformGroupStage: Identifiable {
    let id: TransformPreviewID
    let title: String
    let source: TransformPreviewSource
    let enabled: Bool

    static func sequence(for steps: [SpaceWarpOpValue]) -> [Self] {
        guard let first = steps.first, let groupID = first.groupID else { return [] }
        var stages: [Self] = []
        var prefix: [SpaceWarpOpValue] = []
        for step in steps {
            prefix.append(TransformPreviewSource.ungrouped(step))
            stages.append(Self(id: .groupStep(step.id), title: step.kind.displayName,
                               source: .stack(prefix), enabled: step.isEnabled))
        }
        // The final box always shows the full configured group, including
        // iterations and feedback. A bypassed card shows this chain dimmed.
        stages.append(Self(id: .groupResult(groupID), title: String(localized: "Final preview"),
                           source: .configuredGroup(steps), enabled: true))
        return stages
    }
}

/// Read live values locally so only the changed stage and its successors
/// need new samples. Wrap the chain on narrow panels to keep all steps visible.
struct TransformGroupFlow: View {
    let groupID: UUID
    let cache: ControlStateStore
    let selection: TransformPreviewSelection
    @State private var width: CGFloat = 0
    private static let side: CGFloat = 48
    private static let gap: CGFloat = 16

    /// Reserve one arrow at the end of wrapped rows, then balance the rows.
    static func columns(count: Int, width: CGFloat) -> Int {
        guard count > 0 else { return 1 }
        if CGFloat(count) * (side + gap) - gap <= width { return count }
        let capacity = max(1, Int(width / (side + gap)))
        let rows = (count + capacity - 1) / capacity
        return (count + rows - 1) / rows
    }

    var body: some View {
        geometricContent.environment(\.layoutDirection, .leftToRight)
    }

    /// Geometry and drag coordinates here are physical, so they stay
    /// left-to-right in right-to-left languages while the layout around
    /// them mirrors.
    @ViewBuilder
    private var geometricContent: some View {
        let _ = cache.spaceWarpPreviewRevision
        let steps = cache.spaceWarpStack.filter { $0.groupID == groupID }
        let stages = TransformGroupStage.sequence(for: steps)
        let columns = Self.columns(count: stages.count, width: width)
        let item = GridItem(.flexible(minimum: Self.side, maximum: 88), spacing: Self.gap, alignment: .top)
        LazyVGrid(columns: Array(repeating: item, count: columns), alignment: .leading, spacing: 8) {
            ForEach(Array(stages.enumerated()), id: \.element.id) { index, stage in
                let final = stage.id == .groupResult(groupID)
                VStack(spacing: 4) {
                    TransformThumbnail(id: stage.id, selection: selection, title: stage.title,
                                       source: stage.source, side: Self.side, live: true)
                        .overlay {
                            if final {
                                RoundedRectangle(cornerRadius: 9).strokeBorder(.cyan.opacity(0.65))
                                    .allowsHitTesting(false)
                            }
                        }
                        .opacity(stage.enabled ? 1 : 0.45)
                    Text(stage.title)
                        .font(.caption2.weight(final ? .semibold : .medium))
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.85)
                        .fixedSize(horizontal: false, vertical: true)
                        .strikethrough(!stage.enabled)
                        .foregroundStyle(stage.enabled ? Color.primary : .secondary)
                }
                .frame(maxWidth: .infinity)
                .overlay(alignment: .topTrailing) {
                    if !final {
                        let wrap = (index + 1).isMultiple(of: columns)
                        Image(systemName: wrap ? "arrow.turn.down.left" : "arrow.forward")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: Self.gap, height: Self.side)
                            .offset(x: Self.gap)
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        .padding(.trailing, columns < stages.count ? Self.gap : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .opacity(steps.first?.effectiveGroupEnabled == false ? 0.5 : 1)
        if let active = selection.active, stages.contains(where: { $0.id == active }) {
            InlineTransformPreview(id: active, selection: selection)
        }
    }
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

extension EnvironmentValues {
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
            .transformAnchorPreference(key: TransformSliderGridKey.self, value: .bounds) { grids, viewport in
                for id in grids.keys { grids[id]?.viewport = viewport }
            }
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
    /// A transform already in the scene rests on its icon, as its catalog tile
    /// does. The grid takes over under the pointer, while expanded, and while
    /// one of the card's sliders is using it as a companion.
    var icon: String?
    @State private var lastRender = 0.0
    @State private var grid: TransformGroupGrid?
    @State private var failed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.transformScroll) private var scroll
    @State private var hoverStart: Date?
    @Environment(\.sliderCompanionID) private var companionID
    @Environment(\.parameterSliderPreview) private var sliderFocus

    private var activeGrid: TransformSliderGridKey.Value {
        guard let companionID, sliderFocus?.isCompanion(companionID) == true, let grid else { return [:] }
        return [companionID: .init(grid: grid, side: side)]
    }

    var body: some View {
        let expanded = selection.active == id
        let resting = icon != nil && !expanded && hoverStart == nil && activeGrid.isEmpty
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
                    thumbnail(grid, expanded: expanded)
                        .background(TransformPlotBackground())
                        .opacity(resting ? 0 : 1)
                        .background { if let icon { TransformIconFace(icon: icon, side: side) } }
                        .animation(reduceMotion ? nil : .easeInOut(duration: TransformIconFace.fade), value: resting)
                        .contentShape(Rectangle())
                        .overlay {
                            if expanded || hoverStart != nil {
                                RoundedRectangle(cornerRadius: 9)
                                    .strokeBorder(.cyan.opacity(expanded ? 0.95 : 0.65), lineWidth: 1.5)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 9))
                }
                .buttonStyle(.plain)
                .onHover { inside in hoverStart = inside ? Date() : nil }
                .onDisappear { hoverStart = nil }
                .accessibilityLabel("Preview \(title)")
                .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                .help(expanded ? "Close preview" : "Preview \(title)")
            } else if failed {
                Image(systemName: "square.dashed")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Preview unavailable")
                    .help("Preview unavailable")
            } else if let icon {
                TransformIconFace(icon: icon, side: side).clipShape(RoundedRectangle(cornerRadius: 9))
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(width: side, height: side)
        .preference(key: TransformSliderGridKey.self, value: activeGrid)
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

    /// Reuse the sampled endpoints. Only the hovered grid needs a clock.
    @ViewBuilder
    private func thumbnail(_ grid: TransformGroupGrid, expanded: Bool) -> some View {
        if let hoverStart, !expanded, !reduceMotion, !grid.unchanged {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { tick in
                TransformGroupPlot(grid: grid, progress: TransformIconFace.gridProgress(
                    at: tick.date.timeIntervalSince(hoverStart), afterIcon: icon != nil))
            }
        } else {
            TransformGroupPlot(grid: grid, progress: 1)
        }
    }
}

/// The resting face shared by catalog tiles and the transforms in the scene.
struct TransformIconFace: View {
    /// The icon fades out over the grid at rest, then the grid deforms.
    static let fade = 0.3
    let icon: String
    let side: CGFloat

    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            Image(systemName: icon)
                .font(.system(size: side * 0.38))
                .foregroundStyle(.secondary)
        }
        .accessibilityHidden(true)
    }

    /// How far the grid has deformed, `seconds` into a hover. The guide's
    /// deformation plays at double speed for a quick glance, and waits for the
    /// icon to be gone where there is one.
    static func gridProgress(at seconds: Double, afterIcon: Bool) -> Double {
        TransformGuideArt.gridProgress(at: max(0, seconds - (afterIcon ? fade : 0)) * 2)
    }
}

/// A catalog tile rests on its icon. The sampled grid replaces it under the
/// pointer and while selected. Clicks belong to the enclosing tile.
struct TransformIconPreview: View {
    let icon: String
    let source: TransformPreviewSource
    let hovering: Bool
    let selected: Bool
    var side: CGFloat = 64
    @State private var grid: TransformGroupGrid?
    @State private var hoverStart: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Keep the icon until the samples arrive, so the fade never shows an empty tile.
        let shown = hovering || selected ? grid : nil
        ZStack {
            TransformIconFace(icon: icon, side: side)
            if let shown {
                plot(shown)
                    .background(TransformPlotBackground())
                    .transition(.opacity)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .animation(reduceMotion ? nil : .easeInOut(duration: TransformIconFace.fade), value: shown != nil)
        .task(id: source) {
            let result = await TransformGroupPreviewRenderer.shared.grid(for: source)
            guard !Task.isCancelled else { return }
            grid = result
        }
        .onChange(of: hovering) { _, inside in hoverStart = inside ? Date() : nil }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func plot(_ grid: TransformGroupGrid) -> some View {
        if let hoverStart, !reduceMotion, !grid.unchanged {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { tick in
                TransformGroupPlot(grid: grid, progress: TransformIconFace.gridProgress(
                    at: tick.date.timeIntervalSince(hoverStart), afterIcon: true))
            }
        } else {
            TransformGroupPlot(grid: grid, progress: 1)
        }
    }
}

private struct TransformGroupPlot: View {
    let grid: TransformGroupGrid
    let progress: Double
    var yaw: Double = 0
    var tilt: Double = 0

    var body: some View {
        geometricContent.environment(\.layoutDirection, .leftToRight)
    }

    /// Geometry and drag coordinates here are physical, so they stay
    /// left-to-right in right-to-left languages while the layout around
    /// them mirrors.
    @ViewBuilder
    private var geometricContent: some View {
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

/// Carry the already sampled grid above the panel mask without moving the
/// original button, starting another Metal render, or resizing the row.
struct TransformSliderGridKey: PreferenceKey {
    struct Sample {
        let grid: TransformGroupGrid
        let side: CGFloat
        var viewport: Anchor<CGRect>?
    }

    static var defaultValue: [UUID: Sample] { [:] }

    static func reduce(value: inout [UUID: Sample], nextValue: () -> [UUID: Sample]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}

struct FloatingTransformGrids: View {
    let grids: TransformSliderGridKey.Value
    let rows: [UUID: CGRect]
    let occupied: [CGRect]

    var body: some View {
        GeometryReader { geometry in
            ForEach(rows.keys.sorted { $0.uuidString < $1.uuidString }, id: \.self) { id in
                if let sample = grids[id], let row = rows[id] {
                    let panel = CGRect(origin: .zero, size: geometry.size)
                    let viewport = sample.viewport.map { geometry[$0].intersection(panel) } ?? panel
                    if let frame = Self.placement(for: row, side: sample.side, in: viewport, avoiding: occupied) {
                        TransformGroupPlot(grid: sample.grid, progress: 1)
                            .frame(width: frame.width, height: frame.height)
                            .background(TransformPlotBackground())
                            .clipShape(RoundedRectangle(cornerRadius: 9))
                            .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
                            .position(x: frame.midX, y: frame.midY)
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Align to the label, away from the track and numeric field. Flip
    /// below the row when the upper edge or another active control blocks it.
    static func placement(for row: CGRect, side: CGFloat, in viewport: CGRect,
                          avoiding occupied: [CGRect]) -> CGRect? {
        guard viewport.intersects(row) else { return nil }
        let bounds = viewport.insetBy(dx: 4, dy: 4)
        let x = min(max(bounds.minX, row.minX), bounds.maxX - side)
        for y in [row.minY - 12 - side, row.maxY + 12] {
            let frame = CGRect(x: x, y: y, width: side, height: side)
            if bounds.contains(frame), !occupied.contains(where: { $0.insetBy(dx: -8, dy: -6).intersects(frame) }) {
                return frame
            }
        }
        return nil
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var progress = 1.0
    @State private var playing = false
    @State private var turn = CGSize.zero
    @GestureState private var drag = CGSize.zero
    @State private var scrubbing = false
    @State private var holding = false
    @State private var explained = false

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
                if !grid.unchanged && grid.collapsedPoint == nil {
                    Button { explained.toggle() } label: {
                        Image(systemName: explained ? "info.circle.fill" : "info.circle")
                    }
                    .accessibilityLabel("How to read the grid")
                    .accessibilityValue(explained ? "Shown" : "Hidden")
                    .help("How to read the grid")
                }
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
            if explained && !grid.unchanged && grid.collapsedPoint == nil {
                // The stack warps the point being measured, not the surface.
                Text("The grid shows where sample points go. Shapes shift the opposite way, and folds appear as copies.")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.top, 3)
            }
        }
        .buttonStyle(PreviewButtonStyle())
        .padding(.bottom, 5)
        .background(TransformPlotBackground())
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .modifier(SliderCompanion())
        .onAppear {
            if !reduceMotion && !grid.unchanged {
                progress = 0
                playing = true
            }
        }
        .onChange(of: grid.unchanged) { _, unchanged in
            if unchanged { playing = false; progress = 1 }
        }
        .onChange(of: scrubbing || drag != .zero) { _, active in holdMenu(active) }
        .onDisappear { holdMenu(false) }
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

    private func legend(_ title: LocalizedStringKey, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Capsule().fill(color).frame(width: 11, height: 2)
            Text(title)
        }
    }

    private var playback: some View {
        HStack(spacing: 5) {
            Button {
                // A scrub still easing lands first; its writes would stop playback.
                DragSmoothingClock.shared.settleReleased()
                if progress >= 1 { progress = 0 }
                playing.toggle()
            } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill")
            }
            .accessibilityLabel(playing ? "Pause" : "Play transformation")
            Button("Start") { DragSmoothingClock.shared.settleReleased(); playing = false; progress = 0 }
            ParameterSlider(value: Binding(get: { progress }, set: { playing = false; progress = $0 }),
                   in: 0...1, showsValue: false,
                   onEditingChanged: { editing in
                scrubbing = editing
                if editing { playing = false }
            })
            .tint(.cyan)
            .accessibilityLabel("Grid deformation")
            Button("Result") { DragSmoothingClock.shared.settleReleased(); playing = false; progress = 1 }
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
/// both axes remain available for rotating the grid or a learning diagram.
struct PreviewOrbit: UIGestureRecognizerRepresentable {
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
