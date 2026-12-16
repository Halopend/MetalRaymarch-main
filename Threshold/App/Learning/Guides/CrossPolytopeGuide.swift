import SwiftUI

struct CrossPolytopeGuide: View {
    @Binding var shape: CrossPolytope
    @State private var selection = 0
    @Environment(\.colorScheme) private var scheme

    private var explanation: Text {
        switch shape {
        case .square:
            Text("One X tip and one Y tip form an edge. Four edges enclose a square.", tableName: "Learning")
        case .octahedron:
            Text("Join each edge of the square to either Z tip to make a triangle. The octahedron has 8 triangular faces.", tableName: "Learning")
        case .sixteenCell:
            Text("Join each triangle to either W tip to make a tetrahedron. This is a projection of a 4D polychoron, from Greek for “many spaces”. Its 16 cells are tetrahedra.", tableName: "Learning")
        }
    }

    private var facetNumber: Text {
        switch shape {
        case .square: Text("Edge \(selection + 1) of \(shape.facetCount)", tableName: "Learning")
        case .octahedron: Text("Face \(selection + 1) of \(shape.facetCount)", tableName: "Learning")
        case .sixteenCell: Text("Cell \(selection + 1) of \(shape.facetCount)", tableName: "Learning")
        }
    }

    var body: some View {
        let colors = CoxeterAngle.allCases.map { $0.color(in: scheme) } + [Color.orange]
        VStack(spacing: 7) {
            Text("Mark both ends of each axis equally far from the centre. Join every pair except opposites. Choose one tip per axis below.", tableName: "Learning")
            Picker(selection: $shape) {
                ForEach(CrossPolytope.allCases, id: \.self) { value in
                    Text("\(value.rawValue)D", tableName: "Learning").tag(value)
                }
            } label: {
                Text("Dimension", tableName: "Learning")
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            Text("\(shape.name)  \(shape.symbol)  ·  \(shape.vertexCount) vertices", tableName: "Learning")
                .font(.subheadline.weight(.semibold))
            HStack(spacing: 6) {
                CrossDiagram(shape: shape, selection: selection, colors: colors)
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 146)
                    #if !os(visionOS) || !SPATIAL_PREVIEWS
                    .accessibilityHidden(true)
                    #endif
                VStack(spacing: 3) {
                    ForEach(0..<shape.rawValue, id: \.self) { axis in
                        HStack(spacing: 3) {
                            endpoint(axis, negative: true, color: colors[axis])
                            endpoint(axis, negative: false, color: colors[axis])
                        }
                    }
                }
            }
            .padding(6)
            .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
            facetNumber.fontWeight(.semibold).monospacedDigit()
            explanation.foregroundStyle(.secondary)
        }
        .onChange(of: shape) { _, new in selection &= new.facetCount - 1 }
    }

    private func endpoint(_ axis: Int, negative: Bool, color: Color) -> some View {
        let mask = 1 << axis
        let selected = (selection & mask != 0) == negative
        return Button {
            if negative { selection |= mask } else { selection &= ~mask }
        } label: {
            Text(verbatim: CrossPolytope.endpoint(axis * 2 + (negative ? 1 : 0)))
                .font(.caption.weight(.semibold))
                .foregroundStyle(selected ? color : .secondary)
                #if os(macOS)
                .frame(width: 40, height: 32)
                #else
                .frame(width: 44, height: 44)
                #endif
                .background(color.opacity(selected ? 0.16 : 0.04), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(color, lineWidth: selected ? 1.2 : 0))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(negative ? Text("Negative \(CrossPolytope.axes[axis])", tableName: "Learning")
                                     : Text("Positive \(CrossPolytope.axes[axis])", tableName: "Learning"))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
