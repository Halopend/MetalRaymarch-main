import SwiftUI

/// Explain the same action in the language of mirrors and of permutations.
struct GroupNotationLesson: View {
    @Binding var example: GroupExample
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Picker(String(localized: "Choose a shape", table: "Learning"), selection: $example) {
            ForEach(GroupExample.choices, id: \.self) { choice in
                switch choice {
                case .simplex(let simplex):
                    Text("\(simplex.rawValue)D · \(simplex.name)", tableName: "Learning").tag(choice)
                case .otherSolid(let solid):
                    Text("3D · \(solid.name)", tableName: "Learning").tag(choice)
                }
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .frame(maxWidth: .infinity)

        switch example {
        case .simplex(let simplex):
            if let group = simplex.reflectionGroup {
                simplexNotation(simplex, group: group)
            } else {
                Text("**S₁** is the symmetric group on one object. One point can only stay where it is, so the group has one move. It needs no mirrors.", tableName: "Learning")
                SimplexDiagram(dimension: 0)
            }
        case .otherSolid(let solid):
            solidNotation(solid)
        }
    }

    @ViewBuilder
    private func simplexNotation(_ shape: RegularSimplex, group: String) -> some View {
        HStack(spacing: 4) {
            symbol(group, tint: .p) {
                if shape == .segment {
                    Text("1 basic mirror", tableName: "Learning")
                } else {
                    Text("\(shape.basicMirrors) basic mirrors", tableName: "Learning")
                }
            }
            Text(verbatim: "≅")
                .font(.system(size: 26))
                .accessibilityLabel(Text("is isomorphic to", tableName: "Learning"))
            symbol(shape.permutationGroup, tint: .q) {
                Text("\(shape.vertices) corners", tableName: "Learning")
            }
        }
        .accessibilityElement(children: .combine)
        Text("**A** is the Coxeter label for regular simplices. The small number, or **rank**, counts the mirrors around one region called a chamber.", tableName: "Learning")
        Text("**S** stands for *symmetric group*. Its number counts the corner labels you can rearrange.", tableName: "Learning")

        SimplexDiagram(dimension: shape.rawValue, generatorsOnly: true)
            .padding(8)
            .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))

        if shape == .segment {
            Text("Use **M₁** to swap the ends. Use it again to undo the swap. These are the only two arrangements.", tableName: "Learning")
        } else {
            Text("Try the **M** buttons in order. Each mirror swaps two neighbours in the list. Watch the letter A travel from first to last.", tableName: "Learning", comment: "M labels the mirror buttons. A is a vertex label, not the Coxeter family here.")
            if shape == .tetrahedron {
                Text("The shaded triangle shows the mirror inside the tetrahedron. It cuts the highlighted edge in half and passes through the two corners that stay put.", tableName: "Learning")
            } else if shape == .triangle {
                Text("The dashed mirror line cuts the highlighted edge in half and passes through the corner that stays put.", tableName: "Learning")
            }
            Text("There are **\(shape.mirrorPlanes) mirrors** in all, one for each pair of corners. Just **\(shape.basicMirrors)** are enough because swapping neighbours can put the letters in any order.", tableName: "Learning")
        }
        Text("Every pair of corners is the same distance apart. So every rearrangement preserves all distances and gives exactly one symmetry.", tableName: "Learning")
        Text("**≅** means *isomorphic*. The two descriptions match move for move. Combining reflections has the same effect as combining the corresponding swaps.", tableName: "Learning", comment: "Keep the ≅ symbol. It means an isomorphism, preserving group composition.")
        Text("Count the choices for each position. Each time you place a letter, you have one fewer choice left.", tableName: "Learning")
        Text(verbatim: "\(shape.factors) = \(shape.order)")
            .font(.system(.title3, design: .rounded, weight: .semibold))
            .frame(maxWidth: .infinity)
        Text("Both names count the same **\(shape.order) symmetries**, including the starting arrangement.", tableName: "Learning")
        if shape == .tetrahedron {
            DisclosureGroup {
                Text("An even number of swaps gives a rotation. The **12 rotations**, including doing nothing, form the alternating group **A₄**. The other 12 symmetries reverse orientation.", tableName: "Learning")
                    .padding(.vertical, 4)
                Text("The letter A has two uses. In Coxeter notation **A₄** names the mirror family of the 4D simplex. Writing **W(A₃) ≅ S₄** makes the Coxeter meaning explicit for the tetrahedron.", tableName: "Learning")
            } label: {
                Text("Why do rotations get called A₄?", tableName: "Learning").fontWeight(.medium)
            }
        }
    }

    private func symbol(_ name: String, tint: CoxeterAngle, @ViewBuilder caption: () -> some View) -> some View {
        VStack(spacing: 2) {
            Text(verbatim: name).font(.system(.title, design: .rounded, weight: .semibold))
                .foregroundStyle(tint.color(in: scheme))
            caption().font(.subheadline.weight(.medium))
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(tint.color(in: scheme).opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    private func solidNotation(_ solid: PlatonicSolid) -> some View {
        symbol(solid.group.symbol, tint: .p) { Text(solid.group.familyName) }
        Text("The **3** counts the three basic mirrors around one chamber. The letters **A**, **B** and **H** are family names. They distinguish how the mirrors meet.", tableName: "Learning")
        HStack(spacing: 6) {
            ForEach([solid, solid.dual], id: \.self) { shape in
                VStack {
                    SolidDiagram(solid: shape, tint: CoxeterAngle.p.color(in: scheme),
                                 corner: CoxeterAngle.q.color(in: scheme), rest: 0)
                        .frame(height: 110).accessibilityHidden(true)
                    Text(shape.name).font(.subheadline.weight(.medium))
                    Text(verbatim: shape.symbol).font(.headline)
                }
                .frame(minWidth: 0, maxWidth: .infinity)
            }
        }
        .multilineTextAlignment(.center)
        Text("The tetrahedron’s **A₃** mirrors meet at 60°, 60° and 90°.", tableName: "Learning")
        if solid.group == .octahedral {
            Text("For the cube and octahedron, **B₃** changes one 60° angle to 45°. Both shapes have the same mirror planes.", tableName: "Learning")
        } else {
            Text("For the icosahedron and dodecahedron, **H₃** changes one 60° angle to 36°. Both shapes have the same mirror planes.", tableName: "Learning")
        }
        Text("The three basic reflections generate **\(solid.chamberCount) symmetries**. Altogether there are \(solid.group.mirrorPlanes) mirror planes.", tableName: "Learning")
        Text("Why can’t we rearrange the corners freely here? Neighbours must stay neighbours. Swapping just any two corners can break an edge connection.", tableName: "Learning")
    }
}
