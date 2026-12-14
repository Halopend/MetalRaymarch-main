import SwiftUI

struct CoxeterLesson: View {
    @Binding var sample: SpaceWarpOpValue
    @State private var focus = TransformGuideFocus()

    var body: some View {
        let reading = SchlafliReading(sample)
        Text("The **Coxeter** transform folds points into one mirror chamber. Drag the hollow circle. The filled dot shows where that point lands after folding.", tableName: "Learning")
        TransformGuideDiagram(kind: .coxeter, read: { sample }, focus: focus, coxeterUpdate: { edit in
            edit(&sample)
        })
        .id(sample.id)
        Text("\(reading.symbol) · \(reading.title)", tableName: "Learning").font(.headline)
        Text(reading.explanation)
        Text("Select a number to face its mirror angle. The first number sets the angle between mirrors 1 and 2. The second sets the angle between 2 and 3.", tableName: "Learning")
        #if os(macOS)
        Text("Hover over a half-circle to change its number.", tableName: "Learning").font(.subheadline)
        #else
        Text("Tap a half-circle to change its number.", tableName: "Learning").font(.subheadline)
        #endif
        if reading.r != nil {
            Text("The third number adds a fourth mirror. Its reflections repeat entire cells through space. This pattern is called a **honeycomb**.", tableName: "Learning")
        } else if !coxeterHoneycombOrders(p: reading.p, q: reading.q).isEmpty {
            Text("Try **+ r** to add a fourth mirror and see how whole cells repeat through space.", tableName: "Learning")
        }
        Text("These controls only change the example.", tableName: "Learning").font(.caption).foregroundStyle(.secondary)
    }
}
