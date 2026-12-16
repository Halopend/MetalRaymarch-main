import SwiftUI
import simd

/// The encyclopedia owns its parameter. In Julia Step the same controls
/// edit the operation's real and imaginary offsets and share its probe.
struct JuliaLesson: View {
    @State private var c = JuliaExplorerMath.Preset.study.c
    @State private var seed = SIMD2<Double>.zero

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Square a complex number, add c and repeat. The Mandelbrot map tests the origin for each c. The filled Julia map keeps c fixed and tests every starting point.", tableName: "Learning")
            JuliaExplorer(c: $c, seed: $seed, detail: true)
            Text("Try Rabbit with the seed at zero. Its orbit returns to the origin every three steps. With Dust, the origin escapes. A finite test can confirm escape, but a point that remains may still escape later.", tableName: "Learning")
        }
    }
}

struct JuliaExplorer: View {
    private typealias Math = JuliaExplorerMath
    @Binding var c: SIMD2<Double>
    @Binding var seed: SIMD2<Double>
    @State var detail = false
    @State private var fullPlane = false
    @State private var selectedStep: Int?
    @State private var editing = false

    private var steps: Int { detail ? Math.detailSteps : Math.liveSteps }

    var body: some View {
        let orbit = Math.orbit(seed: seed, c: c, steps: steps)
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Menu {
                    ForEach(Math.Preset.allCases, id: \.self) { preset in
                        Button(preset.rawValue) {
                            c = preset.c
                            seed = .zero
                            fullPlane = false
                            selectedStep = nil
                        }
                    }
                } label: {
                    let name = Math.Preset.allCases.first { simd_distance($0.c, c) < 1e-6 }?.rawValue
                    Label(name ?? String(localized: "Examples"), systemImage: "point.3.connected.trianglepath.dotted")
                }
                .fixedSize()
                Spacer(minLength: 2)
                Picker("Map iterations", selection: $detail) {
                    Text("16 steps").tag(false)
                    Text("96 steps").tag(true)
                }
                .labelsHidden().pickerStyle(.segmented).frame(maxWidth: 190)
            }
            .controlSize(.small)
            Text("Drag c to change the fractal. Drag z₀ to trace its orbit.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 8) {
                JuliaMap(plane: fullPlane ? .mandelbrotFull : .mandelbrot, c: c, steps: steps,
                         probe: $c, orbit: Math.orbit(seed: .zero, c: c, steps: steps), selection: nil)
                JuliaMap(plane: .julia, c: c, steps: steps, probe: $seed, orbit: orbit, selection: selectedStep)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { escapeLegend; unresolved }
                VStack(alignment: .leading, spacing: 4) { escapeLegend; unresolved }
            }
            .font(.caption2)
            #if os(visionOS) && SPATIAL_PREVIEWS
            DisclosureGroup("Orbit on the Riemann sphere") {
                SpatialPlot.julia(orbit, selection: selectedStep)
                    .spatialRotation().frame(height: 235)
                Text("Drag to turn. Zero is at the bottom and infinity at the top. The cyan equator marks radius 1. The mint circle marks radius 4. Tap an iteration below to locate it.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            #endif
            DisclosureGroup("Coordinates", isExpanded: $editing) {
                coordinateRow("c", point: $c, xRange: -2...2, yRange: -2...2)
                coordinateRow("z₀", point: $seed, xRange: -2.07...2.07, yRange: -1.8...1.8)
                Toggle("Full parameter plane", isOn: $fullPlane)
                    .disabled(!insideCrop).toggleStyle(.switch).controlSize(.small)
            }
            Divider()
            iterations(orbit)
        }
        .font(.caption)
        .onChange(of: insideCrop, initial: true) { _, inside in
            if !inside { fullPlane = true }
        }
    }

    private var insideCrop: Bool {
        let uv = Math.Plane.mandelbrot.unit(for: c)
        return simd_reduce_min(uv) >= 0 && simd_reduce_max(uv) <= 1
    }

    private var escapeLegend: some View {
        HStack(spacing: 4) {
            Text("Past radius 4")
            Text("1")
            LinearGradient(colors: JuliaRaster.legend, startPoint: .leading, endPoint: .trailing)
                .frame(width: 52, height: 8).clipShape(Capsule())
            Text(verbatim: "\(steps)")
        }
    }

    private var unresolved: some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(JuliaRaster.interior)
                .frame(width: 10, height: 10).overlay(RoundedRectangle(cornerRadius: 2).stroke(.secondary))
            Text("No escape by \(steps)")
        }
    }

    private func coordinateRow(_ label: String, point: Binding<Math.Point>,
                               xRange: ClosedRange<Double>, yRange: ClosedRange<Double>) -> some View {
        HStack {
            Text(verbatim: label).frame(width: 20)
            ForEach(0..<2, id: \.self) { i in
                let field = Binding<Double>(
                    get: { point.wrappedValue[i] },
                    set: { value in
                        guard value.isFinite else { return }
                        let range = i == 0 ? xRange : yRange
                        point.wrappedValue[i] = min(range.upperBound, max(range.lowerBound, value))
                    })
                TextField(i == 0 ? "Real" : "Imaginary", value: field, format: .number.precision(.fractionLength(0...7)))
                    .accessibilityLabel(i == 0 ? "\(label) real" : "\(label) imaginary")
                    .textFieldStyle(.roundedBorder)
            }
            Text(verbatim: "i")
        }
        .monospacedDigit()
    }

    private func iterations(_ orbit: Math.Orbit) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("First five iterations").fontWeight(.semibold)
                Spacer()
                Button("Seed at zero") { seed = .zero; selectedStep = nil }
                    .disabled(seed == .zero).controlSize(.small)
            }
            HStack {
                Text(verbatim: "n").frame(width: 24)
                Text("Real").frame(maxWidth: .infinity, alignment: .trailing)
                Text("Imaginary").frame(maxWidth: .infinity, alignment: .trailing)
                Text(verbatim: "|zₙ|").frame(maxWidth: .infinity, alignment: .trailing)
            }.foregroundStyle(.secondary)
            ForEach(1...5, id: \.self) { step in
                let point = orbit.firstFive[step - 1]
                let past = step > (orbit.escapeStep ?? steps)
                let escaped = step == orbit.escapeStep
                Button {
                    selectedStep = selectedStep == step ? nil : step
                } label: {
                    HStack {
                        Text(verbatim: "\(step)" + (escaped ? " ↗" : past ? "*" : "")).frame(width: 24)
                        number(point.x)
                        number(point.y)
                        number(simd_length(point))
                    }
                    .padding(.vertical, 4)
                    .foregroundStyle(escaped ? Color.orange : Color.primary)
                    .background(selectedStep == step ? Color.orange.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(past)
                .accessibilityLabel("Iteration \(step), real \(value(point.x)), imaginary \(value(point.y)), radius \(value(simd_length(point)))")
                .accessibilityAddTraits(selectedStep == step ? .isSelected : [])
            }
            if let escaped = orbit.escapeStep, escaped < 5 {
                Text("↗ Escape at step \(escaped). * Later values continue the math beyond the cutoff.")
                    .foregroundStyle(.secondary)
            }
            if let step = selectedStep, step < orbit.points.count {
                let uv = Math.Plane.julia.unit(for: orbit.points[step])
                if simd_reduce_min(uv) < 0 || simd_reduce_max(uv) > 1 {
                    Text("Step \(step) is outside the Julia map.").foregroundStyle(.orange)
                }
            }
        }
        .monospacedDigit()
        .onChange(of: orbit.escapeStep) { _, escape in
            if let step = selectedStep, let escape, step > escape { selectedStep = nil }
        }
    }

    private func number(_ v: Double) -> some View {
        Text(verbatim: value(v)).lineLimit(1).minimumScaleFactor(0.65)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func value(_ v: Double) -> String {
        String(format: abs(v) >= 1000 ? "%.3e" : "%.5f", abs(v) < 0.000005 ? 0 : v)
    }
}

private struct JuliaMap: View {
    typealias Math = JuliaExplorerMath
    let plane: Math.Plane
    let c: Math.Point
    let steps: Int
    @Binding var probe: Math.Point
    let orbit: Math.Orbit
    let selection: Int?
    @State private var image: CGImage?

    var body: some View {
        let isSeed = plane == .julia
        let raster = JuliaRaster(plane: plane, c: isSeed ? c : .zero, steps: steps)
        let coordinate = String(format: "%@ = %.5f %+.5fi", isSeed ? "z₀" : "c", probe.x, probe.y)
        let status = orbit.escapeStep.map { String(localized: "Escaped at \($0)") }
            ?? String(localized: "No escape by \(steps)")
        VStack(alignment: .leading, spacing: 4) {
            Text(isSeed ? "Filled Julia" : "Mandelbrot").fontWeight(.semibold)
            Text(verbatim: coordinate).monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
            GeometryReader { proxy in
                Canvas { context, size in
                    if let image {
                        context.draw(Image(decorative: image, scale: 1), in: CGRect(origin: .zero, size: size))
                    }
                    overlay(&context, size: size)
                }
                .background(Color.black)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { gesture in
                    let unit = Math.Point(gesture.location.x / max(1, proxy.size.width),
                                          gesture.location.y / max(1, proxy.size.height))
                    let point = plane.point(at: unit)
                    probe = isSeed ? point : simd_clamp(point, Math.Point(repeating: -2), Math.Point(repeating: 2))
                })
            }
            .aspectRatio(plane.span.x / plane.span.y, contentMode: .fit)
            Text(status).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Use Coordinates for exact values.")
        .task(id: raster) {
            // The parameter map stays cached while c moves. A seed drag
            // changes only the vector overlay on the Julia map.
            let job = Task.detached(priority: .userInitiated) { raster.image() }
            let result = await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
            if !Task.isCancelled { image = result }
        }
    }

    private func overlay(_ context: inout GraphicsContext, size: CGSize) {
        func location(_ z: Math.Point) -> CGPoint {
            let uv = plane.unit(for: z)
            return CGPoint(x: uv.x * size.width, y: uv.y * size.height)
        }
        func disk(_ z: Math.Point, _ radius: CGFloat) -> Path {
            let p = location(z)
            return Path(ellipseIn: CGRect(x: p.x - radius, y: p.y - radius, width: 2*radius, height: 2*radius))
        }
        if plane == .julia {
            var path = Path()
            let points = orbit.points.map(location)
            path.addLines(points)
            for (a, b) in zip(points, points.dropFirst()).prefix(5) {
                let length = hypot(b.x - a.x, b.y - a.y)
                guard length > 24 else { continue }
                let dx = (b.x - a.x) / length, dy = (b.y - a.y) / length
                let p = CGPoint(x: a.x + dx * min(length * 0.6, 34), y: a.y + dy * min(length * 0.6, 34))
                path.move(to: CGPoint(x: p.x - 4*dx - 2.5*dy, y: p.y - 4*dy + 2.5*dx))
                path.addLine(to: p)
                path.addLine(to: CGPoint(x: p.x - 4*dx + 2.5*dy, y: p.y - 4*dy - 2.5*dx))
            }
            context.stroke(path, with: .color(.black.opacity(0.65)),
                           style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            context.stroke(path, with: .color(.orange),
                           style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
            for p in orbit.points.dropFirst() {
                context.fill(disk(p, 2.5), with: .color(.orange))
            }
        }
        context.fill(disk(probe, 5), with: .color(.orange))
        context.stroke(disk(probe, 5), with: .color(.black), lineWidth: 3)
        context.stroke(disk(probe, 5), with: .color(.white), lineWidth: 1.5)
        if let selection, selection < orbit.points.count {
            context.stroke(disk(orbit.points[selection], 8), with: .color(.yellow), lineWidth: 2)
        }
    }
}

private struct JuliaRaster: Equatable, Sendable {
    let plane: JuliaExplorerMath.Plane
    let c: SIMD2<Double>
    let steps: Int

    private static let stops: [SIMD3<Double>] = [[12, 26, 47], [30, 88, 151], [67, 174, 225], [155, 233, 249]]
    private static let core = SIMD3<Double>(239, 248, 255)
    static let interior = Color(red: core.x/255, green: core.y/255, blue: core.z/255)
    static let legend = stops.map { Color(red: $0.x/255, green: $0.y/255, blue: $0.z/255) }

    func image() -> CGImage? {
        let width = 368, height = 320
        let counts = JuliaExplorerMath.escapeMap(plane: plane, c: c, steps: steps, width: width, height: height)
        guard !counts.isEmpty, !Task.isCancelled else { return nil }
        let palette: [SIMD4<UInt8>] = (0...steps).map { n in
            let t = n > 0 ? log(Double(n)) / log(Double(steps)) * 3 : 0
            let i = min(2, Int(t))
            let color = n == 0 ? Self.core : simd_mix(Self.stops[i], Self.stops[i+1], SIMD3(repeating: t - Double(i)))
            return SIMD4(UInt8(color.x), UInt8(color.y), UInt8(color.z), 255)
        }
        let pixels = counts.map { palette[Int($0)] }
        let bytes = pixels.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: bytes as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
