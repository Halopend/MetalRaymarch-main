import Foundation
import simd

/// Phase is in turns. Outputs are bipolar, with no integration into the saved base value.
struct CycleSignal: Identifiable, Codable, Equatable, Sendable {
    enum Source: String, Codable, CaseIterable, Sendable {
        case sine = "Sine", triangle = "Triangle", saw = "Saw", square = "Square"
        case midi = "MIDI CC", osc = "OSC"
        var external: Bool { self == .midi || self == .osc }

        func sample(_ turns: Float) -> Float {
            let t = turns - floorf(turns)
            switch self {
            case .sine: return sinf(2 * .pi * t)
            case .triangle: return 1 - 4 * abs(t - 0.5)
            case .saw: return 2 * t - 1
            case .square: return t < 0.5 ? 1 : -1
            case .midi, .osc: return 0
            }
        }
    }

    enum Target: Hashable, Codable, Sendable {
        case rotation, position, scalar(Int, String), triplet(String), rotateTriplet(String)

        var title: String {
            switch self {
            case .rotation: return "Scene rotation"
            case .position: return "Scene position"
            case .scalar(_, let name): return name
            case .triplet(let name): return name + " · XYZ"
            case .rotateTriplet(let name): return name + " · Rotate"
            }
        }

        var degrees: Bool {
            switch self {
            case .rotation, .rotateTriplet: return true
            default: return false
            }
        }

        var scalar: Bool {
            if case .scalar = self { return true }
            return false
        }

        static func choices(_ params: [FormulaParamDescriptor]) -> [Target] {
            let visible = params.filter { $0.isBool != true && $0.isHidden != true && (0..<16).contains($0.index) }
            var targets: [Target] = [.rotation, .position]
            for group in FormulaTripletDetector.triplets(in: visible) {
                targets += [.triplet(group.groupName), .rotateTriplet(group.groupName)]
            }
            return targets + visible.map { .scalar($0.index, $0.name) }
        }

        func resolve(_ params: [FormulaParamDescriptor]) -> [FormulaParamDescriptor] {
            switch self {
            case .rotation, .position: return []
            case .scalar(let index, let name):
                return Array(params.filter { $0.index == index && $0.name == name }.prefix(1))
            case .triplet(let name), .rotateTriplet(let name):
                guard let group = FormulaTripletDetector.triplets(in: params).first(where: { $0.groupName == name }) else { return [] }
                return [group.x, group.y, group.z]
            }
        }
    }

    var id = UUID()
    var enabled = true
    var source = Source.sine
    var target = Target.rotation
    var frequency: Float = 0.1
    var amplitude = SIMD3<Float>(0, 30, 0)
    var phase = SIMD3<Float>.zero
    var linked = true

    func output(turns: Float, external: SIMD3<Float>) -> SIMD3<Float> {
        var value = SIMD3<Float>.zero
        for i in 0..<3 {
            let channel = linked ? 0 : i
            let wave = source.external ? external[channel] : source.sample(turns + phase[channel] / 360)
            value[i] = amplitude[i] * wave
        }
        return value
    }

    static func rotation(_ angles: SIMD3<Float>) -> simd_quatf {
        let a = angles * (Float.pi / 180)
        let x = simd_quatf(angle: a.x, axis: [1, 0, 0])
        let y = simd_quatf(angle: a.y, axis: [0, 1, 0])
        let z = simd_quatf(angle: a.z, axis: [0, 0, 1])
        return z * y * x
    }
}

/// Resolved only when editing assignments or replacing the formula.
struct CycleRuntime {
    struct Lane {
        let signal: CycleSignal
        let fields: [FormulaParamDescriptor]
        var turns: Double
    }
    var lanes: [Lane] = []
    var slots: [Int] = []
    var midi = SIMD3<Float>.zero
    var osc = SIMD3<Float>.zero

    mutating func configure(_ signals: [CycleSignal], params: [FormulaParamDescriptor]) {
        let numeric = params.filter { $0.isBool != true && $0.isHidden != true && (0..<16).contains($0.index) }
        let previous = lanes
        lanes = signals.map { signal in
            Lane(signal: signal, fields: signal.target.resolve(numeric),
                 turns: previous.first { $0.signal.id == signal.id }?.turns ?? 0)
        }
        slots = lanes.filter { $0.signal.enabled }.flatMap { $0.fields.map(\.index) }
    }

    mutating func advance(_ dt: Float) {
        for i in lanes.indices where lanes[i].signal.enabled && !lanes[i].signal.source.external {
            let delta = Double(dt) * Double(lanes[i].signal.frequency)
            lanes[i].turns = (lanes[i].turns + delta).truncatingRemainder(dividingBy: 1)
        }
    }

    func apply(to geometry: inout GeometryConfig, bindings: FormulaGeometryBindings?) {
        for lane in lanes where lane.signal.enabled {
            let signal = lane.signal
            let value = signal.output(turns: Float(lane.turns), external: signal.source == .midi ? midi : osc)
            switch signal.target {
            case .rotation:
                geometry.worldRotation = simd_normalize(CycleSignal.rotation(value) * geometry.worldRotation)
            case .position:
                geometry.position += value
            case .triplet, .rotateTriplet, .scalar:
                var base = SIMD3<Float>.zero
                for (i, field) in lane.fields.enumerated() {
                    base[i] = FormulaCatalog.getParam(geometry.formulaParams, index: field.index)
                }
                let result = signal.target.degrees ? CycleSignal.rotation(value).act(base) : base + value
                for (i, field) in lane.fields.enumerated() {
                    let v = min(field.max, max(field.min, result[i]))
                    FormulaCatalog.setParam(&geometry.formulaParams, index: field.index, value: v)
                    if bindings?.minDistance == field.index { geometry.minDistance = v }
                    if bindings?.foldingLimit == field.index { geometry.foldingLimit = v }
                    if bindings?.sphereRadius == field.index { geometry.sphereRadius = v }
                    if bindings?.fractalScale == field.index { geometry.fractalScale = v }
                }
            }
        }
    }
}
