import SwiftUI

struct CycleSignalEditor: View {
    let cache: ControlStateStore
    let settings: RenderSettings
    let inputs: CycleInputs

    var body: some View {
        let _ = cache.fractalType
        let params = settings.cycleParameters
        let choices = CycleSignal.Target.choices(params)
        VStack(alignment: .leading, spacing: 12) {
            Menu {
                ForEach(choices, id: \.self) { target in
                    Button(target.title) {
                        var signal = CycleSignal()
                        signal.target = target
                        if !target.degrees { signal.amplitude = .init(repeating: 0.1) }
                        cache.setCycleSignals(cache.cycleSignals + [signal])
                    }
                }
            } label: { Label("Add signal", systemImage: "plus.circle") }
            if cache.cycleSignals.isEmpty {
                Text("Choose a target to cycle around its saved value. For a full turn, use Saw with a 180° amplitude on one axis.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(cache.cycleSignals) { item in
                CycleCard(signal: Binding(get: {
                    cache.cycleSignals.first { $0.id == item.id } ?? item
                }, set: { value in
                    cache.setCycleSignals(cache.cycleSignals.map { $0.id == item.id ? value : $0 })
                }), settings: settings, available: choices.contains(item.target)) {
                    cache.setCycleSignals(cache.cycleSignals.filter { $0.id != item.id })
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Toggle("MIDI input", isOn: Binding(get: { inputs.midiOn }, set: inputs.setMIDI))
                Text("Send CC 16, 17 and 18 to Threshold Cycling for X, Y and Z. All channels are accepted.")
                Toggle("Local OSC input", isOn: Binding(get: { inputs.oscOn }, set: inputs.setOSC))
                Text("Send UDP to 127.0.0.1 port 9000 at /threshold/cycle with one or three floats from −1 to 1.")
                if !inputs.message.isEmpty { Text(inputs.message).foregroundStyle(.orange) }
            }.font(.caption).moduleCard(.blue)
        }
    }
}

private struct CycleCard: View {
    @Binding var signal: CycleSignal
    let settings: RenderSettings
    let available: Bool
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Toggle(signal.target.title, isOn: $signal.enabled)
                Button(role: .destructive, action: remove) {
                    Image(systemName: "trash")
                }.accessibilityLabel("Remove signal")
            }
            CycleScope(signal: signal, settings: settings)
            if !available {
                Text("This target is missing from the current formula.").font(.caption)
            }
            Picker("Source", selection: $signal.source) {
                ForEach(CycleSignal.Source.allCases, id: \.self) { source in
                    Text(source.rawValue).tag(source)
                }
            }
            if !signal.source.external {
                control("Rate (Hz)", $signal.frequency, 0.01...5)
            }
            if !signal.target.scalar {
                Toggle(signal.source.external ? "Use X for all axes" : "In phase", isOn: $signal.linked)
            }
            if !signal.source.external {
                if signal.linked || signal.target.scalar {
                    control("Phase (°)", $signal.phase.x, 0...360)
                } else {
                    Button("Space axes 120° apart") { signal.phase = [0,120,240] }
                }
            }
            ForEach(0..<(signal.target.scalar ? 1 : 3), id: \.self) { i in
                let axis = signal.target.scalar ? "" : ["X ", "Y ", "Z "][i]
                control(axis + (signal.target.degrees ? "Rotation (°)" : "Amplitude"),
                        $signal.amplitude[i], signal.target.degrees ? -180...180 : -2...2)
                if !signal.source.external && !signal.linked && !signal.target.scalar {
                    control(axis + "Phase (°)", $signal.phase[i], 0...360)
                }
            }
        }.moduleCard(.purple)
    }

    private func control(_ label: String, _ value: Binding<Float>, _ range: ClosedRange<Float>) -> some View {
        let bounded = Binding<Float>(get: { min(range.upperBound, max(range.lowerBound, value.wrappedValue)) },
                                     set: { if $0.isFinite { value.wrappedValue = min(range.upperBound, max(range.lowerBound, $0)) } })
        return VStack(spacing: 2) {
            HStack {
                Text(label)
                Spacer()
                TextField(label, value: bounded, format: .number.precision(.fractionLength(0...3)))
                    .frame(width: 82).multilineTextAlignment(.trailing)
            }.font(.caption.monospacedDigit())
            Slider(value: bounded, in: range).accessibilityLabel(label)
        }
    }
}

private struct CycleScope: View {
    let signal: CycleSignal
    let settings: RenderSettings
    @State private var history: [SIMD3<Float>] = []
    @State private var turns: Float = 0
    private let colors: [Color] = [.cyan, .orange, .mint]
    private let samples = 120

    var body: some View {
        let points = signal.source.external ? history : (0...samples).map {
            signal.output(turns: turns + Float($0 - samples) / Float(samples), external: .zero)
        }
        let count = signal.target.scalar ? 1 : 3
        VStack(spacing: 5) {
            Canvas { context, size in
                let w = size.width - 32
                let h = size.height / CGFloat(count)
                for axis in 0..<count {
                    let color = colors[axis]
                    let y = (CGFloat(axis) + 0.5) * h
                    let peak = max(0.000001, abs(signal.amplitude[axis]))
                    let label = signal.target.scalar ? "∿" : ["X","Y","Z"][axis]
                    context.draw(Text(verbatim: label).font(.caption.bold()).foregroundColor(color), at: CGPoint(x: 13, y: y))
                    var grid = Path()
                    grid.move(to: CGPoint(x: 24, y: y))
                    grid.addLine(to: CGPoint(x: 24 + w, y: y))
                    for step in 0...4 {
                        let x = 24 + w * CGFloat(step) / 4
                        grid.move(to: CGPoint(x: x, y: y - h/2))
                        grid.addLine(to: CGPoint(x: x, y: y + h/2))
                    }
                    context.stroke(grid, with: .color(.white.opacity(0.16)), lineWidth: 1)
                    var trace = Path()
                    for (i, point) in points.enumerated() {
                        let fraction = CGFloat(samples + 1 - points.count + i) / CGFloat(samples)
                        let p = CGPoint(x: 24 + w * fraction, y: y - h * 0.38 * CGFloat(point[axis] / peak))
                        if i == 0 { trace.move(to: p) } else { trace.addLine(to: p) }
                        if i == points.count - 1 {
                            context.fill(Path(ellipseIn: CGRect(x: p.x-3.5, y: p.y-3.5, width: 7, height: 7)), with: .color(color))
                        }
                    }
                    context.stroke(trace, with: .color(color), lineWidth: 1.8)
                }
            }
            .frame(height: CGFloat(count) * 44)
            .background(Color(red: 0.035, green: 0.07, blue: 0.13), in: RoundedRectangle(cornerRadius: 10))
            HStack {
                Text(signal.source.external ? "Recent input" : "One cycle · normalized")
                Spacer()
                Text(signal.enabled ? "Now" : "Paused")
            }.font(.caption2).foregroundStyle(.secondary)
            #if os(visionOS) && SPATIAL_PREVIEWS
            if count == 3 {
                SpatialPlot.signal(points, rotation: signal.target.degrees)
                    .spatialRotation().frame(height: 174)
                Text(signal.target.degrees ? "Axis tips · composed rotation" : "XYZ displacement · normalized")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            #endif
        }
        #if os(visionOS) && SPATIAL_PREVIEWS
        .accessibilityElement(children: .contain)
        #else
        .accessibilityElement(children: .ignore)
        #endif
        .accessibilityLabel("Signal waveform")
        .accessibilityValue((0..<count).map { ["X","Y","Z"][$0] + String(format: " %.2f", points.last?[$0] ?? 0) }.joined(separator: ", "))
        .task(id: signal) {
            history.removeAll(keepingCapacity: true)
            while !Task.isCancelled {
                let live = settings.cyclePreview(signal.id)
                turns = live.turns
                if !signal.enabled { break }
                if signal.source.external {
                    history.append(signal.output(turns: 0, external: live.input))
                    if history.count > samples + 1 { history.removeFirst() }
                }
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }
}
