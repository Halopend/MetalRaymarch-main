import SwiftUI

/// The first number selects a face. The second counts faces at a vertex.
/// These change live even when the name of the symmetry group stays put.
struct SchlafliGuide: View {
    let reading: SchlafliReading
    @Environment(\.colorScheme) private var scheme
    @State private var expanded = false

    var body: some View {
        VStack(spacing: 6) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "book")
                    Text("\(reading.symbol) · \(reading.title)", tableName: "Learning").fontWeight(.medium)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").imageScale(.small)
                }
                .frame(maxWidth: .infinity, minHeight: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? Text("Expanded", tableName: "Learning") : Text("Collapsed", tableName: "Learning"))
            .help(Text("Read the Schläfli symbol", tableName: "Learning"))
            if expanded {
                if let solid = reading.solid {
                    ShapePair(solid: solid, compareNames: false)
                    let p = Text(verbatim: String(reading.p)).foregroundColor(CoxeterAngle.p.color(in: scheme))
                    let q = Text(verbatim: String(reading.q)).foregroundColor(CoxeterAngle.q.color(in: scheme))
                    Text("\(p) sides per face · \(q) faces at each vertex", tableName: "Learning")
                        .fontWeight(.medium)
                    Text("**\(solid.numberRoot)** means \(solid.faceCount). Greek *hédra* means a seat or base.", tableName: "Learning")
                }
                Text(reading.explanation)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 5)
                switch reading.pattern {
                case .solid(let solid):
                    GroupNotationLink(solid: solid)
                    EncyclopediaLink(topic: .chambers, reading: reading)
                case .honeycomb:
                    EncyclopediaLink(topic: .coxeter, reading: reading)
                case .dihedral:
                    EncyclopediaLink(topic: .angles, reading: reading)
                case .euclideanTiling, .hyperbolicTiling:
                    EncyclopediaLink(topic: .tilings, reading: reading)
                }
            }
        }
        .font(.caption)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 6)
        .background(.primary.opacity(expanded ? 0.04 : 0), in: RoundedRectangle(cornerRadius: 8))
    }
}
