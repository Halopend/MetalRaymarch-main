import Foundation
import Synchronization

// MARK: - Shared Parameter Taxonomy

enum ParameterLayer: String, Codable, Sendable {
    case ui
    case gesture
    case music
}


struct ParameterGroup: Hashable, Codable, Sendable {
    let title: String
}

// MARK: - Parameter projection

/// UI projection of one parameter. Both controls use Float operations at the
/// engine boundary; toggle presentation reads/writes normalized 0/1 values.
/// Mutable layer history remains exclusively in ParameterPipeline.
struct ParameterNode: Sendable, Identifiable {
    enum Kind: Sendable { case scalar, toggle }

    let spec: ControlSpec
    let group: ParameterGroup?
    let isGestureMappable: Bool
    let kind: Kind
    let ui: UIBinding

    var id: String { spec.id }
    var name: String { spec.name }
    var icon: String { spec.icon }
    var range: ClosedRange<Float> { spec.range }
    var motionStrategy: ParameterMotionStrategy { spec.motionStrategy }
    var readValue: @MainActor @Sendable (ControlStateStore) -> Float { ui.read }
    var writeValue: @MainActor @Sendable (ControlStateStore, Float) -> Void { ui.write }
}

extension ParameterNode {
    init(descriptor: ParameterDescriptor, group: ParameterGroup?) {
        self.init(spec: descriptor.spec, group: group,
                  isGestureMappable: descriptor.gesture?.isMappable ?? false,
                  kind: .scalar, ui: descriptor.ui)
    }
}

// MARK: - Layered Value Stack

private struct ParameterLayerEntry: Sendable {
    var rawValue: Float
    var smoothingTime: Float?
    private(set) var lastResolved: Float
    private(set) var lastTimestamp: TimeInterval

    init(rawValue: Float,
         smoothingTime: Float?,
         timestamp: TimeInterval) {
        self.rawValue = rawValue
        self.smoothingTime = smoothingTime
        self.lastResolved = rawValue
        self.lastTimestamp = timestamp
    }

    mutating func resolvedValue(at timestamp: TimeInterval) -> Float {
        guard let smoothingTime, smoothingTime > 0 else {
            lastResolved = rawValue
            lastTimestamp = timestamp
            return rawValue
        }

        let dt = max(0, timestamp - lastTimestamp)
        let decay = exp(-dt / max(0.001, Double(smoothingTime)))
        let alpha = Float(1.0 - decay)
        let resolved = lastResolved + (rawValue - lastResolved) * alpha
        lastResolved = resolved
        lastTimestamp = timestamp
        return resolved
    }
}

struct ParameterLayerStack: Sendable {
    /// Default smoothing time (seconds) applied to all non-music parameter changes.
    /// Provides frame-rate-independent exponential lerp that eliminates jitter/stagger
    /// from gesture input noise and discrete slider steps.
    static let defaultSmoothingTime: Float = 0.08

    private var ui: ParameterLayerEntry?
    private var gesture: ParameterLayerEntry?
    private var music: ParameterLayerEntry?

    private(set) var defaultValue: Float
    private(set) var range: ClosedRange<Float>

    /// The current manual anchor, including a gesture which has taken ownership
    /// from the slider. Audio is excluded so it is composed exactly once.
    var baseRawValue: Float? { gesture?.rawValue ?? ui?.rawValue }

    init(defaultValue: Float, range: ClosedRange<Float>, timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        self.defaultValue = defaultValue
        self.range = range
        self.ui = ParameterLayerEntry(rawValue: defaultValue, smoothingTime: nil, timestamp: timestamp)
    }


    mutating func setBaseIfNeeded(_ value: Float, timestamp: TimeInterval) {
        guard ui == nil else { return }
        ui = ParameterLayerEntry(rawValue: value, smoothingTime: nil, timestamp: timestamp)
    }

    /// Force the anchor (`.ui`) layer to a fresh value, bypassing the one-shot
    /// `setBaseIfNeeded` guard. Used when the user manually re-sets a parameter
    /// (slider) so the additive music layer modulates around the new value
    /// instead of a stale bootstrap. `clearGesture` drops any prior gesture
    /// override so the manual value is authoritative.
    mutating func recenterBase(to value: Float, timestamp: TimeInterval, clearGesture: Bool) {
        ui = ParameterLayerEntry(rawValue: value, smoothingTime: nil, timestamp: timestamp)
        if clearGesture { gesture = nil }
    }

    @discardableResult
    mutating func apply(layer: ParameterLayer,
                        value: Float,
                        smoothingTime: Float?,
                        timestamp: TimeInterval) -> Float {
        // A new slider edit takes manual ownership from an earlier gesture.
        if layer == .ui { gesture = nil }
        // Clamp absolute-valued layers at input. Music is additive (offset from
        // anchor) so its raw value is intentionally unclamped — the final clamp
        // in resolvedValue() catches the sum.
        let clamped: Float
        if layer == .music {
            clamped = value
        } else {
            clamped = min(range.upperBound, max(range.lowerBound, value))
        }

        // Music bypasses smoothing entirely; all other layers get at least
        // the default smoothing time so parameter shifts lerp over time.
        let effectiveSmoothingTime: Float? = (layer == .music)
            ? smoothingTime
            : (smoothingTime ?? Self.defaultSmoothingTime)

        // Preserve previous smoothing state (lastResolved / lastTimestamp)
        // from an existing entry so the exponential lerp carries forward.
        // Creating a fresh entry each frame was resetting lastResolved = rawValue,
        // which zeroed out the lerp delta and killed all smoothing.
        if var existing = get(for: layer) {
            existing.rawValue = clamped
            existing.smoothingTime = effectiveSmoothingTime
            set(entry: existing, for: layer)
        } else {
            let entry = ParameterLayerEntry(rawValue: clamped, smoothingTime: effectiveSmoothingTime, timestamp: timestamp)
            set(entry: entry, for: layer)
        }
        return resolvedValue(at: timestamp)
    }

    mutating func resolvedValue(at timestamp: TimeInterval) -> Float {
        // Copy layer entries to locals to avoid overlapping access on self
        var uiEntry = ui
        var gestureEntry = gesture
        var musicEntry = music

        var value = Self.resolve(entry: &uiEntry, at: timestamp) ?? defaultValue

        if let g = Self.resolve(entry: &gestureEntry, at: timestamp) {
            value = g
        }

        if let m = Self.resolve(entry: &musicEntry, at: timestamp) {
            value += m
        }

        // Write back smoothed state
        ui = uiEntry
        gesture = gestureEntry
        music = musicEntry

        return min(range.upperBound, max(range.lowerBound, value))
    }

    // MARK: - Internal helpers

    private func get(for layer: ParameterLayer) -> ParameterLayerEntry? {
        switch layer {
        case .ui: return ui
        case .gesture: return gesture
        case .music: return music
        }
    }

    private static func resolve(entry: inout ParameterLayerEntry?, at timestamp: TimeInterval) -> Float? {
        guard var entryValue = entry else { return nil }
        let resolved = entryValue.resolvedValue(at: timestamp)
        entry = entryValue
        return resolved
    }

    private mutating func set(entry: ParameterLayerEntry?, for layer: ParameterLayer) {
        switch layer {
        case .ui: ui = entry
        case .gesture: gesture = entry
        case .music: music = entry
        }
    }
}

// MARK: - Batching + Registration

struct ParameterNodeBatch: Sendable {
    let fractalType: FractalModelType
    let floatNodes: [ParameterNode]
    let boolNodes: [ParameterNode]
    let floatNodeByFormulaIndex: [Int: ParameterNode]

    /// Combined view for UI iteration (float + bool nodes in original order).
    var allNodes: [ParameterNode] {
        floatNodes + boolNodes
    }

    init(fractalType: FractalModelType,
         floatNodes: [ParameterNode] = [],
         boolNodes: [ParameterNode] = [],
         floatNodeByFormulaIndex: [Int: ParameterNode] = [:]) {
        self.fractalType = fractalType
        self.floatNodes = floatNodes
        self.boolNodes = boolNodes
        self.floatNodeByFormulaIndex = floatNodeByFormulaIndex
    }
}

/// Startup-built registry of parameter nodes shared across UI and rendering.
/// Formula batches are rebuilt behind a Mutex; all published nodes are values.
final class ParameterNodeRegistry: Sendable {
    static let shared = ParameterNodeRegistry()

    private struct FormulaState: Sendable {
        var batches: [FractalModelType: ParameterNodeBatch]
        // Revision, not just formula ID: editing the same formula must rebuild.
        var customBatchToken: String?
    }
    private let formulaState: Mutex<FormulaState>
    let routedNodes: [String: ParameterNode]

    private init() {
        routedNodes = Dictionary(uniqueKeysWithValues: ParameterCatalog.routedDescriptors.map { descriptor in
            let title = descriptor.id.hasPrefix("effect.") ? "Post-Processing"
                : descriptor.id.hasPrefix("space.") ? "Space Transform" : "Fractal Geometry"
            return (descriptor.id, ParameterNode(descriptor: descriptor, group: ParameterGroup(title: title)))
        })

        var batches: [FractalModelType: ParameterNodeBatch] = [:]
        for type in FractalModelType.allCases {
            batches[type] = Self.buildFormulaBatch(for: type)
        }
        self.formulaState = Mutex(FormulaState(
            batches: batches,
            customBatchToken: FormulaCatalog.shared.customRegistrationToken()
        ))
    }

    func formulaBatch(for type: FractalModelType) -> ParameterNodeBatch {
        formulaState.withLock { state in
            if type == .custom {
                let token = FormulaCatalog.shared.customRegistrationToken()
                if token != state.customBatchToken {
                    state.batches[type] = token == nil
                        ? ParameterNodeBatch(fractalType: type)
                        : Self.buildFormulaBatch(for: type)
                    state.customBatchToken = token
                }
            }
            return state.batches[type] ?? ParameterNodeBatch(fractalType: type)
        }
    }

    func node(for type: FractalModelType, formulaIndex: Int) -> ParameterNode? {
        formulaBatch(for: type).floatNodeByFormulaIndex[formulaIndex]
    }

    func gestureBindableTriplets(for type: FractalModelType) -> [GestureBindableTriplet] {
        guard let descriptor = FormulaCatalog.shared.descriptor(for: type) else { return [] }
        let batch = formulaBatch(for: type)

        // Detect xyz groups by looking for params with names ending in .x, .y, .z
        // that share the same prefix (e.g. "Mins.x", "Mins.y", "Mins.z")
        var prefixGroups: [String: [(FormulaParamDescriptor, ParameterNode)]] = [:]
        for param in descriptor.params {
            guard !(param.isBool ?? false) else { continue }
            let name = param.name
            for suffix in [".x", ".y", ".z"] {
                if name.hasSuffix(suffix) {
                    let prefix = String(name.dropLast(suffix.count))
                    if let node = batch.floatNodeByFormulaIndex[param.index] {
                        prefixGroups[prefix, default: []].append((param, node))
                    }
                }
            }
        }

        var triplets: [GestureBindableTriplet] = []
        for (prefix, members) in prefixGroups.sorted(by: { $0.key < $1.key }) {
            guard members.count == 3 else { continue }
            let xMember = members.first { $0.0.name.hasSuffix(".x") }
            let yMember = members.first { $0.0.name.hasSuffix(".y") }
            let zMember = members.first { $0.0.name.hasSuffix(".z") }
            guard let x = xMember, let y = yMember, let z = zMember else { continue }

            let lo = min(x.0.min, y.0.min, z.0.min)
            let hi = max(x.0.max, y.0.max, z.0.max)

            triplets.append(GestureBindableTriplet(
                fractalType: type,
                groupName: prefix,
                xNodeID: x.1.id,
                yNodeID: y.1.id,
                zNodeID: z.1.id,
                xFormulaIndex: x.0.index,
                yFormulaIndex: y.0.index,
                zFormulaIndex: z.0.index,
                range: lo...hi,
                display: GestureDisplayMetadata(
                    title: "\(prefix) XYZ",
                    subtitle: descriptor.name,
                    // Match the icon family of the triplet's scalar components so the
                    // same concept reads identically across the two-hand and single-
                    // finger menus (e.g. a "Scale" group uses the scale glyph, not move.3d).
                    icon: Self.icon(for: prefix)
                )
            ))
        }
        return triplets
    }

    func gestureBindableParameters(for type: FractalModelType) -> [GestureBindableParameter] {
        formulaBatch(for: type).floatNodes.map { node in
            let pieces = node.id.split(separator: ".")
            let formulaIndex = pieces.count >= 3 ? Int(pieces[2]) : nil
            return GestureBindableParameter(
                fractalType: type,
                parameterNodeID: node.id,
                formulaIndex: formulaIndex,
                display: GestureDisplayMetadata(
                    title: node.name,
                    subtitle: node.group?.title,
                    icon: node.icon
                )
            )
        }
    }

    /// Cross-fractal core/effect scalars that are gesture-mappable but aren't
    /// formula params (e.g. sphere-projection blend/radius). Surfaced with
    /// `formulaIndex == nil` so the gesture system treats them as universal —
    /// they read/write through the dispatcher's core descriptors and survive a
    /// fractal-type switch. `fractalType` is set to the current type only for
    /// display context; binding identity is by node id.
    func gestureBindableCoreParameters(for type: FractalModelType) -> [GestureBindableParameter] {
        // Slice 6: derive from the catalog (was a hardcoded id list) — routed
        // descriptors flagged `surfacesAsScalarGesture`. Declaration order matches the
        // former hardcoded order, so the finger-binding menu is unchanged.
        ParameterCatalog.routedDescriptors
            .filter { $0.gesture?.surfacesAsScalarGesture == true }
            .compactMap { descriptor -> GestureBindableParameter? in
                guard let node = routedNodes[descriptor.id],
                      node.isGestureMappable else { return nil }
                return GestureBindableParameter(
                    fractalType: type,
                    parameterNodeID: node.id,
                    formulaIndex: nil,
                    display: GestureDisplayMetadata(
                        title: node.name,
                        subtitle: node.group?.title,
                        icon: node.icon
                    )
                )
            }
    }

    func node(for binding: GestureBindableParameter) -> ParameterNode? {
        if let formulaNode = formulaBatch(for: binding.fractalType).floatNodes.first(where: { $0.id == binding.parameterNodeID }) {
            return formulaNode
        }
        // Universal core/effect scalars (sphere projection) live outside the
        // per-fractal formula batch.
        return routedNodes[binding.parameterNodeID]
    }

    private static func buildFormulaBatch(for type: FractalModelType) -> ParameterNodeBatch {
        guard let descriptor = FormulaCatalog.shared.descriptor(for: type) else {
            return ParameterNodeBatch(fractalType: type)
        }

        let group = ParameterGroup(title: descriptor.name)
        var seenFormulaIndices: Set<Int> = []
        var floatNodes: [ParameterNode] = []
        var boolNodes: [ParameterNode] = []
        var floatNodeByFormulaIndex: [Int: ParameterNode] = [:]

        for param in descriptor.params {
            guard !(param.isHidden ?? false) else { continue }
            assert(
                seenFormulaIndices.insert(param.index).inserted,
                "Duplicate formula parameter index \(param.index) for fractal type \(type.rawValue)"
            )

            let node = Self.makeFormulaNode(for: type, param: param, group: group)
            if node.kind == .toggle {
                boolNodes.append(node)
                continue
            }

            floatNodes.append(node)
            floatNodeByFormulaIndex[param.index] = node
        }

        return ParameterNodeBatch(
            fractalType: type,
            floatNodes: floatNodes,
            boolNodes: boolNodes,
            floatNodeByFormulaIndex: floatNodeByFormulaIndex
        )
    }

    private static func displayLabel(for rawName: String) -> String {
        let raw = rawName.replacingOccurrences(of: ".", with: " ")
        var result = ""
        for (index, char) in raw.enumerated() {
            if index > 0 && char.isUppercase && raw[raw.index(raw.startIndex, offsetBy: index - 1)].isLowercase {
                result += " "
            }
            result += String(char)
        }
        return result
    }

    private static func icon(for rawName: String) -> String {
        let name = rawName.lowercased()
        if name.contains("scale") { return "arrow.up.left.and.arrow.down.right" }
        if name.contains("power") { return "bolt" }
        if name.contains("bailout") || name.contains("threshold") { return "exclamationmark.triangle" }
        if name.contains("julia") { return "sparkle" }
        if name.contains("offset") { return "arrow.up.and.down.and.arrow.left.and.right" }
        if name.contains("fold") { return "arrow.triangle.branch" }
        if name.contains("size") || name.contains("rad") { return "circle.dashed" }
        if name.contains("rot") || name.contains("angle") || name.contains("twiddle") { return "arrow.trianglehead.2.clockwise.rotate.90" }
        if name.contains("phi") { return "fibrechannel" }
        if name.contains("de") { return "ruler" }
        if name.hasPrefix("c.") || name.hasPrefix("g.") { return "cube" }
        if name.contains("pre") { return "arrow.right" }
        if name.contains("bubble") { return "circle.grid.3x3" }
        return "slider.horizontal.3"
    }

    private static func formulaMotionStrategy(for type: FractalModelType,
                                              index: Int) -> ParameterMotionStrategy {
        type.descriptor.geometryBindings?.indices.contains(index) == true ? .smoothDamp : .layerLerp
    }

    private static func makeFormulaNode(for type: FractalModelType,
                                        param: FormulaParamDescriptor,
                                        group: ParameterGroup) -> ParameterNode {
        let index = param.index
        let isToggle = param.isBool == true
        let spec = ControlSpec(
            id: ParameterTargetID.formula(fractalType: type, formulaIndex: index, name: param.name),
            name: Self.displayLabel(for: param.name),
            icon: Self.icon(for: param.name),
            range: param.min...param.max,
            defaultValue: param.default,
            motionStrategy: isToggle ? .none : Self.formulaMotionStrategy(for: type, index: index))
        return ParameterNode(
            spec: spec, group: group, isGestureMappable: !isToggle,
            kind: isToggle ? .toggle : .scalar,
            ui: UIBinding(
                read: { cache in
                    let value = FormulaCatalog.getParam(cache.formulaParams, index: index)
                    return isToggle ? (value > 0.5 ? 1 : 0) : value
                },
                write: { cache, value in
                    if !isToggle, let settings = cache.renderSettings, settings.isAnimationPlaying {
                        settings.setManualFormulaParamOverride(index: index, value: value)
                        cache.formulaParams = settings.formulaParams
                    } else {
                        let value = isToggle ? (value > 0.5 ? Float(1) : 0) : value
                        FormulaCatalog.setParam(&cache.formulaParams, index: index, value: value)
                        cache.renderSettings?.formulaParams = cache.formulaParams
                    }
                },
                persists: true))
    }

}
