import SwiftUI

// MARK: - Scroll Proxy Environment

struct ScrollProxyKey: EnvironmentKey {
    nonisolated(unsafe) static let defaultValue: ScrollViewProxy? = nil
}

extension EnvironmentValues {
    var scrollProxy: ScrollViewProxy? {
        get { self[ScrollProxyKey.self] }
        set { self[ScrollProxyKey.self] = newValue }
    }
}

struct ParameterNodeGroup: Identifiable {
    let id: String
    let triplet: GestureBindableTriplet?
    let nodes: [ParameterNode]
    /// Set when the group is a min/max pair edited on range bars.
    var range: ParameterRangeGroup? = nil
    /// A 2D pad over two of the parameters, or a colour well over three. The
    /// rows stay below it: they carry the music, gesture and range tools.
    var control: EffectControlLayout.Item? = nil
}

/// A min/max pair from `FormulaRangeDetector`: one bar, or three for XYZ.
struct ParameterRangeGroup {
    let title: String
    let lower: [ParameterNode]
    let upper: [ParameterNode]
}

private struct FormulaParameterSection: Identifiable {
    let id: String
    let title: String?
    var groups: [ParameterNodeGroup]
}

struct FormulaParamsEditor: View {
    @Bindable var cache: ControlStateStore
    @State private var cachedGroups: [ParameterNodeGroup] = []
    @State private var selectedSection = ""

    private var descriptor: FormulaDescriptor? {
        FormulaCatalog.shared.descriptor(for: cache.fractalType)
    }

    private var parameterBatch: ParameterNodeBatch {
        ParameterNodeRegistry.shared.formulaBatch(for: cache.fractalType)
    }

    private static func buildNodeGroups(for fractalType: FractalModelType) -> [ParameterNodeGroup] {
        let batch = ParameterNodeRegistry.shared.formulaBatch(for: fractalType)
        let triplets = ParameterNodeRegistry.shared.gestureBindableTriplets(for: fractalType)
        var groups: [ParameterNodeGroup] = []
        var processedIDs: Set<String> = []

        for node in batch.allNodes {
            if processedIDs.contains(node.id) { continue }

            if let triplet = triplets.first(where: {
                $0.xNodeID == node.id || $0.yNodeID == node.id || $0.zNodeID == node.id
            }) {
                let tripletNodes = batch.allNodes.filter {
                    $0.id == triplet.xNodeID || $0.id == triplet.yNodeID || $0.id == triplet.zNodeID
                }
                groups.append(ParameterNodeGroup(id: triplet.groupName, triplet: triplet, nodes: tripletNodes))
                for tNode in tripletNodes {
                    processedIDs.insert(tNode.id)
                }
            } else {
                groups.append(ParameterNodeGroup(id: node.id, triplet: nil, nodes: [node]))
                processedIDs.insert(node.id)
            }
        }

        // Min/max pairs: merge the two sides into one range group where the
        // first of them was.
        guard let params = batch.definition.parameters?.params else { return groups }
        for pair in FormulaRangeDetector.pairs(in: params) {
            let lower = pair.lower.compactMap { batch.floatNodeByFormulaIndex[$0] }
            let upper = pair.upper.compactMap { batch.floatNodeByFormulaIndex[$0] }
            guard lower.count == pair.lower.count, upper.count == pair.upper.count else { continue }
            let ids = Set((lower + upper).map(\.id))
            guard let position = groups.firstIndex(where: { $0.nodes.contains { ids.contains($0.id) } }) else { continue }
            groups.removeAll { $0.nodes.contains { ids.contains($0.id) } }
            groups.insert(ParameterNodeGroup(
                id: "range.\(pair.title)", triplet: nil, nodes: lower + upper,
                range: ParameterRangeGroup(title: pair.title, lower: lower, upper: upper)
            ), at: min(position, groups.count))
        }
        return groups
    }

    /// The formula's own layout: its source's lines for a custom formula, its
    /// catalog entry's for a built-in one.
    private var layout: EffectControlLayout? {
        cache.fractalType == .custom ? cache.customFormulaLayout : descriptor?.controlLayout
    }

    /// The controls in layout order. A set edited as one (an XYZ triplet, a
    /// min/max pair) sits where its first control is.
    private var editorSections: [FormulaParameterSection] {
        guard let layout else {
            return [FormulaParameterSection(id: "", title: nil, groups: cachedGroups)]
        }
        var remaining = cachedGroups
        func take(_ indices: [Int]) -> [ParameterNodeGroup] {
            let ids = Set(indices.compactMap { parameterBatch.nodeByFormulaIndex[$0]?.id })
            let taken = remaining.filter { $0.nodes.contains { ids.contains($0.id) } }
            remaining.removeAll { group in taken.contains { $0.id == group.id } }
            return taken
        }
        var sections: [FormulaParameterSection] = layout.sections.compactMap { section in
            let groups = section.items.flatMap { item -> [ParameterNodeGroup] in
                var taken = take(item.indices)
                if case .parameter = item { return taken }
                guard !taken.isEmpty else { return [] }
                // Plain rows join the control that edits them in one box.
                if taken.allSatisfy({ $0.triplet == nil && $0.range == nil }) {
                    return [ParameterNodeGroup(id: item.id, triplet: nil, nodes: taken.flatMap(\.nodes), control: item)]
                }
                taken[0].control = item
                return taken
            }
            return groups.isEmpty ? nil : FormulaParameterSection(id: section.id, title: section.title, groups: groups)
        }
        if !remaining.isEmpty {
            if sections.isEmpty { sections.append(FormulaParameterSection(id: "", title: nil, groups: [])) }
            sections[sections.count - 1].groups += remaining
        }
        return sections
    }

    /// What an XYZ set is called: the words its rows share ("Offset X", "Y"
    /// and "Z"), else its section's or its pad's name.
    private func title(of group: ParameterNodeGroup, in section: FormulaParameterSection) -> String? {
        let prefixes = Set(group.nodes.map { FormulaTripletDetector.axisSplit($0.name)?.prefix })
        if prefixes.count == 1, let shared = prefixes.first, let shared { return shared }
        if case .pad(let pad)? = group.control { return pad.title }
        return section.title
    }

    private func value(at index: Int) -> Binding<Float> {
        Binding(
            get: { parameterBatch.nodeByFormulaIndex[index]?.readValue(cache) ?? 0 },
            set: { value in
                guard let node = parameterBatch.nodeByFormulaIndex[index] else { return }
                cache.dispatchParameterOperation(ParameterOperation(
                    targetID: node.id, source: .slider, value: value,
                    frameIndex: UInt64(Date().timeIntervalSince1970 * 1000)
                ))
            }
        )
    }

    /// The pad or colour well at the top of a group's box.
    @ViewBuilder private func control(for group: ParameterNodeGroup) -> some View {
        let params = descriptor?.params ?? []
        switch group.control {
        case .pad(let pad)?:
            if let x = params.first(where: { $0.index == pad.x }), let y = params.first(where: { $0.index == pad.y }) {
                EffectPadControl(title: pad.title, gradient: pad.gradient, flipY: pad.flipY,
                                 x: x.onPad(spanning: pad.xRange), y: y.onPad(spanning: pad.yRange),
                                 xValue: value(at: pad.x), yValue: value(at: pad.y),
                                 showsTitle: group.triplet == nil, showsFields: false)
            }
        case .color(let color)?:
            EffectColorControl(title: color.title, red: value(at: color.red), green: value(at: color.green),
                               blue: value(at: color.blue))
        case .range(let range)?:
            if let lower = params.first(where: { $0.index == range.lower }), let upper = params.first(where: { $0.index == range.upper }) {
                EffectRangeControl(title: range.title, lower: value(at: range.lower), upper: value(at: range.upper),
                                   bounds: min(lower.min, upper.min)...max(lower.max, upper.max))
            }
        case .parameter?, nil:
            EmptyView()
        }
    }

    @ViewBuilder private func rows(of section: FormulaParameterSection) -> some View {
        ForEach(section.groups) { group in
            VStack(spacing: 6) {
                if let triplet = group.triplet {
                    TripletRow(cache: cache, triplet: triplet, displayTitle: title(of: group, in: section))
                }
                control(for: group)
                if let range = group.range {
                    ParameterRangeRows(cache: cache, range: range)
                } else {
                    ForEach(group.nodes) { node in
                        ParameterNodeRow(cache: cache, node: node).id(node.id)
                        if node.id == "formula.1.0.Power" {
                            PowerQuickPicker(cache: cache, node: node)
                        }
                    }
                }
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.06)))
        }
    }

    var body: some View {
        if let desc = descriptor, !parameterBatch.allNodes.isEmpty {
            VStack(spacing: 8) {
                HStack {
                    Label("\(desc.name) Parameters", systemImage: cache.fractalType.icon)
                        .font(.headline)
                    Spacer()
                    Button {
                        cache.resetFormulaParams()
                    } label: {
                        Label("Reset", systemImage: AppIcons.arrowCounterclockwise)
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Reset to defaults")
                }

                Text(cache.fractalType.summary)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)

                // Mandelbox's Scale is the shared `fractalScale` setting, not a
                // catalog parameter, so it is added here to sit with the rest.
                if cache.fractalType == .mandelbox {
                    CatalogSliderRow(spec: ControlCatalog.fractalScale, cache: cache, label: "Scale",
                                     icon: "arrow.up.left.and.arrow.down.right",
                                     musicTargetID: ParameterTargetID.Core.fractalScale)
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.06)))
                }

                let sections = editorSections
                let named = sections.filter { $0.title != nil }
                ForEach(sections.filter { $0.title == nil }) { rows(of: $0) }
                if named.count >= 2 {
                    // Two or more sections are tabs, as in the effect panels.
                    let current = named.first { $0.id == selectedSection } ?? named[0]
                    LayoutSectionPicker(titles: named.map(\.id),
                                        selection: Binding(get: { current.id }, set: { selectedSection = $0 }))
                    rows(of: current)
                } else if let only = named.first {
                    Text((only.title ?? "").localizedDisplay)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 6)
                    rows(of: only)
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.purple.opacity(0.06)))
            .onAppear { cachedGroups = Self.buildNodeGroups(for: cache.fractalType) }
            .onChange(of: cache.fractalType) { _, newType in cachedGroups = Self.buildNodeGroups(for: newType) }
            // A live formula edit keeps fractalType == .custom while changing
            // the descriptor; the hash is the edit signal the sliders follow.
            .onChange(of: cache.activeCustomFormulaHash) { _, _ in
                cachedGroups = Self.buildNodeGroups(for: cache.fractalType)
            }
        }
    }
}

/// A min/max pair on range bars: one bar, or X/Y/Z bars for a box.
private struct ParameterRangeRows: View {
    @Bindable var cache: ControlStateStore
    let range: ParameterRangeGroup

    private static let axes: [(String, Color)] = [
        ("X", Color(red: 1.0, green: 0.6, blue: 0.48)),
        ("Y", Color(red: 0.53, green: 0.88, blue: 0.56)),
        ("Z", Color(red: 0.42, green: 0.7, blue: 1.0)),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.left.and.right.square")
                    .font(.caption)
                    .frame(width: 16)
                    .accessibilityHidden(true)
                Text(range.title.localizedDisplay)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("min … max")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            ForEach(Array(zip(range.lower, range.upper).enumerated()), id: \.offset) { index, ends in
                let isBox = range.lower.count == 3
                RangeBarRow(
                    label: isBox ? Self.axes[index].0 : range.title,
                    labelColor: isBox ? Self.axes[index].1 : .primary,
                    lower: value(of: ends.0),
                    upper: value(of: ends.1),
                    bounds: min(ends.0.range.lowerBound, ends.1.range.lowerBound)...max(ends.0.range.upperBound, ends.1.range.upperBound),
                    tint: isBox ? Self.axes[index].1 : .purple,
                    labelWidth: isBox ? 16 : 0
                )
            }
        }
    }

    private func value(of node: ParameterNode) -> Binding<Float> {
        Binding(
            get: { node.readValue(cache) },
            set: { value in
                // Same limits as the node's own slider, widened ranges included;
                // the pipeline applies the final clamp.
                let limits = ParameterRangeOverrides.clampRange(
                    forFormula: node.id, default: node.range, step: node.countStep ?? 0)
                let clamped = min(max(value, limits.lowerBound), limits.upperBound)
                cache.dispatchParameterOperation(ParameterOperation(
                    targetID: node.id, source: .slider, value: clamped,
                    frameIndex: UInt64(Date().timeIntervalSince1970 * 1000)
                ))
            }
        )
    }
}

private struct ParameterNodeRow: View {
    private var operationFrameIndex: UInt64 { UInt64(Date().timeIntervalSince1970 * 1000) }
    @Bindable var cache: ControlStateStore
    let node: ParameterNode

    /// When true, shows the sensitivity slider instead of the parameter slider.
    @Environment(\.scrollProxy) private var scrollProxy
    @State private var isFlipped: Bool = false
    /// Local copy of this parameter's gesture sensitivity for the slider binding.
    @State private var sensitivityValue: Float = GestureSensitivityStore.defaultSensitivity

    /// Small dead-zone around the midpoint so neutral 1.0x is easy to land on.
    private let sensitivityNeutralSnapThreshold: Float = 0.02

    /// Slider position in [0,1] where 0.5 is neutral (1.0x).
    /// Left half maps to reduced sensitivity, right half maps to increased sensitivity.
    private var sensitivitySliderPosition: Binding<Float> {
        Binding(
            get: {
                let minValue = GestureSensitivityStore.range.lowerBound
                let maxValue = GestureSensitivityStore.range.upperBound
                let clamped = min(max(sensitivityValue, minValue), maxValue)

                // Log-space mapping gives symmetric precision below/above 1.0x.
                // 0.0 -> 0.1x, 0.5 -> 1.0x, 1.0 -> 10.0x.
                let exponent = log10f(clamped)
                return min(max((exponent + 1.0) * 0.5, 0.0), 1.0)
            },
            set: { position in
                let defaultValue = GestureSensitivityStore.defaultSensitivity
                let clampedPosition = min(max(position, 0.0), 1.0)

                if abs(clampedPosition - 0.5) <= sensitivityNeutralSnapThreshold {
                    sensitivityValue = defaultValue
                } else {
                    let exponent = (clampedPosition * 2.0) - 1.0
                    sensitivityValue = powf(10.0, exponent)
                }
            }
        )
    }

    private var supportsGestureShortcuts: Bool {
#if os(visionOS)
        true
#else
        false
#endif
    }

    var body: some View {
        if node.kind == .toggle {
            let boolNode = node
            HStack(spacing: 8) {
                Image(systemName: boolNode.icon).font(.caption).frame(width: 16)
                Text(boolNode.name.localizedDisplay)
                    .font(.subheadline)
                    .frame(width: 135, alignment: .leading)
                    .lineLimit(1)
                Spacer()
                Toggle("", isOn: Binding<Bool>(
                    get: { boolNode.readValue(cache) > 0.5 },
                    set: { value in
                        cache.dispatchParameterOperation(
                            ParameterOperation(
                                targetID: boolNode.id,
                                source: .slider,
                                value: value ? 1.0 : 0.0,
                                frameIndex: operationFrameIndex
                            )
                        )
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .compactSwitchSize()
            }
            .frame(minHeight: 32)
        }

        if node.kind == .choice {
            HStack(spacing: 8) {
                Image(systemName: node.icon).font(.caption).frame(width: 16)
                EffectChoiceRow(name: node.name, choices: node.choices, value: Binding(
                    get: { node.readValue(cache) },
                    set: { value in
                        cache.dispatchParameterOperation(ParameterOperation(
                            targetID: node.id, source: .slider, value: value, frameIndex: operationFrameIndex))
                    }))
            }
        }

        if node.kind == .scalar {
            let floatNode = node
            ZStack {
                // ── FRONT: Normal parameter slider ──
                if !isFlipped {
                    frontFace(floatNode: floatNode)
                        .transition(.opacity.combined(with: .scale(scale: 0.97)))
                }

                // ── BACK: Gesture sensitivity slider ──
                if isFlipped {
                    backFace(floatNode: floatNode)
                        .transition(.opacity.combined(with: .scale(scale: 0.97)))
                }
            }
            .animation(.easeInOut(duration: 0.25), value: isFlipped)
            .onAppear {
                sensitivityValue = GestureSensitivityStore.shared.sensitivity(for: floatNode.id)
            }
            .onChange(of: isFlipped) { _, flipped in
                if flipped {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(150))
                        withAnimation(.easeInOut(duration: 0.3)) {
                            scrollProxy?.scrollTo(node.id, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Front Face (Parameter Slider)

    @ViewBuilder
    private func frontFace(floatNode: ParameterNode) -> some View {
        // The live music-modulated value is shown by the DerivedValueGhost marker
        // overlaid on the slider track (EffectSliderRow `musicTargetID`), so no
        // separate diagnostic bar is needed here.
        frontFaceControls(floatNode: floatNode)
    }

    @ViewBuilder
    private func frontFaceControls(floatNode: ParameterNode) -> some View {
        HStack(spacing: 4) {
            EffectSliderRow(
                icon: floatNode.icon,
                label: floatNode.name,
                value: Binding<Float>(
                    get: { floatNode.readValue(cache) },
                    set: { value in
                        cache.dispatchParameterOperation(
                            ParameterOperation(
                                targetID: floatNode.id,
                                source: .slider,
                                value: value,
                                frameIndex: operationFrameIndex
                            )
                        )
                    }
                ),
                range: floatNode.sliderRange ?? floatNode.range,
                enabled: .constant(true),
                onChanged: {},
                showToggle: false,
                compactLabelWidth: 100,
                reservesTrailingSpace: false,
                musicTargetID: floatNode.id,
                allowsRangeOverride: floatNode.countStep == nil,
                step: floatNode.countStep
            )

            if floatNode.isGestureMappable {
                if supportsGestureShortcuts, let formulaBinding = floatGestureBinding {
                    Menu {
                        // Filter hand modes: triplets only work on single-hand
                        let isTriplet: Bool = { if case .parameterTriplet = formulaBinding { return true }; return false }()
                        let validModes: [GestureHandMode] = isTriplet ? [.left, .right] : GestureHandMode.allCases
                        ForEach(validModes, id: \.self) { mode in
                            Menu(mode.displayName) {
                                ForEach(FingerDigit.allCases, id: \.self) { finger in
                                    let slot = GestureSlot(hand: mode, finger: finger)
                                    let isCurrentSlot = currentGestureSlot == slot
                                    Button {
                                        cache.setGestureBinding(formulaBinding, for: slot)
                                    } label: {
                                        HStack {
                                            Label(finger.displayName, systemImage: finger.icon)
                                            if isCurrentSlot {
                                                Image(systemName: AppIcons.checkmark)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        if currentGestureSlot != nil {
                            Divider()
                            Button("Clear Gesture") { clearGestureMapping() }
                        }
                    } label: {
                        Image(systemName: currentGestureSlot != nil ? (currentGestureSlot!.hand.icon) : AppIcons.handPointUpLeftFill)
                            .font(.caption)
                            .foregroundStyle(currentGestureSlot != nil ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                            .frame(width: 20)
                    }
                    .help(currentGestureSlot.map { "\($0.hand.displayName) \($0.finger.displayName)" } ?? String(localized: "Assign hand gesture"))
                }

            }
        }
    }

    // MARK: - Back Face (Gesture Sensitivity + Music Shortcuts)

    @ViewBuilder
    private func backFace(floatNode: ParameterNode) -> some View {
        VStack(spacing: 4) {
            // ── Row 1: Gesture sensitivity ──
            HStack(spacing: 8) {
                #if !os(iOS)
                Image(systemName: AppIcons.gaugeWithDotsNeedle67percent)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .frame(width: 16)

                Text("Sensitivity")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .frame(width: 66, alignment: .leading)
                    .lineLimit(1)
                #endif

                  ParameterSlider(value: sensitivitySliderPosition,
                      in: 0...1, title: "Sensitivity",
                      display: String(format: "%.1fx", locale: .current, sensitivityValue),
                      // The track is log-spaced: 0 -> 0.1x, 0.5 -> 1x, 1 -> 10x.
                      entry: .custom(toEntry: { pow(10, $0 * 2 - 1) },
                                     fromEntry: { $0 > 0 ? (log10($0) + 1) / 2 : 0 }),
                      valueWidth: 32)
                    .tint(.orange)
                    .onChange(of: sensitivityValue) { _, newVal in
                        GestureSensitivityStore.shared.setSensitivity(newVal, for: floatNode.id)
                    }


                Button {
                    sensitivityValue = GestureSensitivityStore.defaultSensitivity
                    GestureSensitivityStore.shared.resetSensitivity(for: floatNode.id)
                } label: {
                    Image(systemName: AppIcons.arrowCounterclockwise)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(width: 16)
                }
                .buttonStyle(.borderless)

                Button {
                    isFlipped = false
                } label: {
                    Image(systemName: AppIcons.arrowUturnBackward)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(width: 16)
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.orange.opacity(0.06))
        )
    }

    // MARK: - Helpers

    private var floatGestureBinding: GestureActionBinding? {
        guard node.kind == .scalar else { return nil }
        let floatNode = node
        let pieces = floatNode.id.split(separator: ".")
        guard pieces.count >= 3, let index = Int(pieces[2]) else { return nil }
        return .parameter(GestureBindableParameter(
            fractalType: cache.fractalType,
            parameterNodeID: floatNode.id,
            formulaIndex: index,
            display: GestureDisplayMetadata(title: floatNode.name, subtitle: floatNode.group?.title, icon: floatNode.icon)
        ))
    }

    private var currentGestureSlot: GestureSlot? {
        guard let binding = floatGestureBinding else { return nil }
        return cache.gestureSlot(for: binding)
    }

    private func clearGestureMapping() {
        guard let slot = currentGestureSlot else { return }
        cache.setGestureBinding(.core(.none), for: slot)
    }

}

// MARK: - Power Quick Picker (Mandelbulb)

/// Segmented control for quickly selecting common Mandelbulb integer power values.
private struct PowerQuickPicker: View {
    @Bindable var cache: ControlStateStore
    let node: ParameterNode

    private static let presets: [(label: String, value: Float)] = [
        ("2", 2), ("3", 3), ("4", 4), ("5", 5),
        ("6", 6), ("8", 8), ("10", 10), ("12", 12), ("16", 16)
    ]

    private var currentPower: Float {
        node.kind == .scalar ? node.readValue(cache) : 8
    }

    /// Selected index matching one of the presets, or nil if the slider is at a custom value.
    private var selectedIndex: Int? {
        Self.presets.firstIndex { abs($0.value - currentPower) < 0.25 }
    }

    var body: some View {
        HStack(spacing: 4) {
            Spacer().frame(width: 16) // align with slider icon column

            ForEach(Array(Self.presets.enumerated()), id: \.offset) { idx, preset in
                Button {
                    applyPower(preset.value)
                } label: {
                    Text(preset.label)
                        .font(.caption2.weight(selectedIndex == idx ? .bold : .regular))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 5)
                                .fill(selectedIndex == idx ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.08))
                        )
                        .foregroundStyle(selectedIndex == idx ? Color.accentColor : .secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 2)
        .frame(height: 26)
    }

    private func applyPower(_ value: Float) {
        guard node.kind == .scalar else { return }
        let floatNode = node
        // Write directly to cache so the slider binding refreshes immediately
        floatNode.writeValue(cache, value)
        // Also dispatch through the parameter operation system for render settings
        let frameIndex = UInt64(Date().timeIntervalSince1970 * 1000)
        cache.dispatchParameterOperation(
            ParameterOperation(
                targetID: floatNode.id,
                source: .slider,
                value: value,
                frameIndex: frameIndex
            )
        )
    }
}

// MARK: - Multi-Axis Gesture Assignment

private struct TripletRow: View {
    @Bindable var cache: ControlStateStore
    let triplet: GestureBindableTriplet
    var displayTitle: String? = nil

    private var binding: GestureActionBinding { .parameterTriplet(triplet) }

    private var currentSlot: GestureSlot? {
        cache.gestureSlot(for: binding)
    }

    private var supportsGestureShortcuts: Bool {
#if os(visionOS)
        true
#else
        false
#endif
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: AppIcons.move3d)
                    .font(.caption)
                    .foregroundStyle(.purple)
                    .frame(width: 16)

                Text((displayTitle ?? triplet.display.title).localizedDisplay)
                    .font(.subheadline)
                    .lineLimit(1)

                Spacer()

                if supportsGestureShortcuts {
                    Menu {
                        ForEach([GestureHandMode.left, .right], id: \.self) { hand in
                            Menu(hand.displayName) {
                                ForEach(FingerDigit.allCases, id: \.self) { finger in
                                    let slot = GestureSlot(hand: hand, finger: finger)
                                    let isCurrent = currentSlot == slot
                                    Button {
                                        cache.setGestureBinding(binding, for: slot)
                                    } label: {
                                        HStack {
                                            Label(finger.displayName, systemImage: finger.icon)
                                            if isCurrent { Image(systemName: AppIcons.checkmark) }
                                        }
                                    }
                                }
                            }
                        }
                        if currentSlot != nil {
                            Divider()
                            Button("Clear") {
                                if let slot = currentSlot {
                                    cache.setGestureBinding(.core(.none), for: slot)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if let slot = currentSlot {
                                Image(systemName: slot.hand.icon)
                                Text("\(slot.hand.displayName) \(slot.finger.displayName)")
                            } else {
                                Text("Not Assigned")
                            }
                            Image(systemName: AppIcons.chevronUpChevronDown)
                                .font(.caption2)
                        }
                        .font(.caption)
                        .foregroundStyle(currentSlot != nil ? .green : .secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(currentSlot != nil ? Color.green.opacity(0.1) : Color.secondary.opacity(0.08))
                        )
                    }
                }
            }

        }
    }
}
