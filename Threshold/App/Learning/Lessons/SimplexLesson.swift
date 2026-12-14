import SwiftUI

struct SimplexLesson: View {
    @Binding var simplex: RegularSimplex

    var body: some View {
        Text("On a **regular simplex**, every pair of corners is the same distance apart. Any rearrangement of the corners fits the original shape.", tableName: "Learning")
        Picker(String(localized: "Simplex dimension", table: "Learning"), selection: $simplex) {
            ForEach(RegularSimplex.allCases, id: \.self) { example in
                Text("\(example.rawValue)D", tableName: "Learning").tag(example)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: .infinity)
        VStack(spacing: 5) {
            Group {
                if simplex == .point {
                    Text("Point · 1 symmetry", tableName: "Learning")
                } else {
                    Text("\(simplex.name) · \(simplex.order) symmetries", tableName: "Learning")
                }
            }
            .font(.headline)
            SimplexDiagram(dimension: simplex.rawValue)
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
        GroupNotationLink(simplex: simplex)
        example
        if simplex != .point {
            Text("Choose a home for the first letter. There are **\(simplex.vertices) choices**. The next has one fewer, until the last letter has just one.", tableName: "Learning")
            Text(verbatim: "\(simplex.factors) = \(simplex.order)")
                .font(.system(.title3, design: .rounded, weight: .semibold)).monospacedDigit()
                .frame(maxWidth: .infinity)
        }
    }

    private var example: Text {
        switch simplex {
        case .point:
            Text("The only move is to leave the point where it is. This is the identity.", tableName: "Learning")
        case .segment:
            Text("Keep both ends in place or reflect the segment across its midpoint. That gives two ways to match the original.", tableName: "Learning")
        case .triangle:
            Text("An equilateral triangle has three turns, counting the starting position, and three flips. Two different swaps in a row give a turn.", tableName: "Learning")
        case .tetrahedron:
            Text("A regular tetrahedron has four triangular faces. Hold one corner fixed and the other three can still trade places in all six ways a triangle can.", tableName: "Learning")
        case .fiveCell:
            Text("The five boundary pieces of a regular 5-cell are tetrahedra. Fix one corner and the other four form a tetrahedron with 24 symmetries. There are five choices for that first corner.", tableName: "Learning")
        }
    }
}
