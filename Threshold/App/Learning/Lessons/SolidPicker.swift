import SwiftUI

struct SolidPicker: View {
    @Binding var solid: PlatonicSolid

    var body: some View {
        Picker(selection: $solid) {
            ForEach(PlatonicSolid.allCases, id: \.self) { shape in
                Text("\(shape.name)  \(shape.symbol)", tableName: "Learning").tag(shape)
            }
        } label: {
            Text("Regular solid", tableName: "Learning")
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .frame(maxWidth: .infinity)
    }
}
