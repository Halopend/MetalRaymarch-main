import SwiftUI
import VerifiedEngine

/// What was changed of a scene's formula since it was opened.
struct FormulaChanges: Equatable {
    var values: [Int: Float] = [:], iterations: Int?
}

/// The controls of the formula a scene is made of, at the values it was saved with.
struct SceneFormula: View {
    let file: SceneFile
    @Binding var changes: FormulaChanges
    var body: some View {
        Section(file.formula?.name ?? "Formula") {
            if let formula = file.formula {
                Dial("Iterations", Binding { Double(changes.iterations ?? file.iterations) } set: { changes.iterations = Int($0) }, 1...Double(max(file.iterations, 30)), step: 1)
                ForEach(formula.parameters) { p in FormulaRow(parameter: p, saved: file.value(p), value: Binding { changes.values[p.index] ?? file.value(p) } set: { changes.values[p.index] = $0 }) }
                Button("Use the Scene's Values") { changes = FormulaChanges() }.disabled(changes == FormulaChanges())
            } else {
                Text("This scene is a plain solid or a repeat of one, so it has no formula to change.").font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

/// One control of a formula: a switch, a choice or a slider.
struct FormulaRow: View {
    let parameter: FormulaFile.Parameter
    /// A saved value may lie outside the range its file declares. The slider reaches it.
    var saved: Float?
    @Binding var value: Float
    var body: some View {
        let p = parameter
        if p.isSwitch { Toggle(p.name, isOn: Binding { value >= 0.5 } set: { value = $0 ? 1 : 0 }) }
        else if !p.choices.isEmpty { Picker(p.name, selection: $value) { ForEach(p.choices, id: \.value) { Text($0.name).tag($0.value) } } }
        else { Dial(p.name, Binding { Double(value) } set: { value = Float($0) }, Double(min(p.range.lowerBound, saved ?? p.initial))...Double(max(p.range.upperBound, saved ?? p.initial))) }
    }
}

struct Dial: View {
    let title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double?
    init(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, step: Double? = nil) { self.title = title; self.value = value; self.range = range; self.step = step }
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack { Text(title); Spacer(); Text(String(format: step == nil ? "%.2f" : "%.0f", value.wrappedValue)).monospacedDigit().foregroundStyle(.secondary) }
            Group {
                if let step { Slider(value: value, in: range, step: step) } else { Slider(value: value, in: range) }
            }.labelsHidden().accessibilityLabel(title)
        }
    }
}
