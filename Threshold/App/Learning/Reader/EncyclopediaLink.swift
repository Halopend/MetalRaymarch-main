import SwiftUI

extension EnvironmentValues {
    /// An embedded explanation can open the reader or navigate within a
    /// reader already on screen, without presenting a second sheet.
    @Entry var learningReader: Binding<SymmetryStudy>? = nil
}

/// Reusable shortcut for the original solid and the simplex lessons.
struct GroupNotationLink: View {
    @Environment(\.learningReader) private var reader
    private let example: GroupExample

    init(solid: PlatonicSolid) { example = GroupExample(solid: solid) }
    init(simplex: RegularSimplex) { example = .simplex(simplex) }

    private var title: Text {
        switch example {
        case .simplex:
            Text("Why \(example.notation)?", tableName: "Learning", comment: "A relationship between symmetry group symbols, such as A₃ ≅ S₄.")
        case .otherSolid(let solid):
            Text("\(solid.group.familyName) · Why \(example.notation)?", tableName: "Learning")
        }
    }

    var body: some View {
        Group {
            if let reader {
                Button { reader.wrappedValue.explain(example) } label: { label }
            } else {
                LearningSheetLink(study: study) { label }
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.tint)
    }

    private var study: SymmetryStudy {
        var page = SymmetryStudy()
        page.explain(example)
        return page
    }

    private var label: some View {
        HStack(spacing: 6) {
            Image(systemName: "questionmark.circle")
            title.fontWeight(.medium)
            Spacer(minLength: 0)
            Image(systemName: "chevron.forward").imageScale(.small)
        }
        .font(.subheadline)
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: 42)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
        .contentShape(Rectangle())
    }
}

struct EncyclopediaLink: View {
    let topic: SymmetryTopic
    var solid: PlatonicSolid = .tetrahedron
    var reading: SchlafliReading?

    var body: some View {
        LearningSheetLink(study: SymmetryStudy(topic: topic, solid: solid, reading: reading)) {
            Label {
                Text("Encyclopedia · \(topic.title)", tableName: "Learning")
            } icon: {
                Image(systemName: "books.vertical")
            }
            .font(.caption.weight(.medium))
            .frame(maxWidth: .infinity, minHeight: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.tint)
    }
}

private struct LearningSheetLink<Label: View>: View {
    let study: SymmetryStudy
    @ViewBuilder let label: Label
    @State private var presented = false
    @Environment(\.menuAdjustmentActions) private var menuActions

    var body: some View {
        Button { presented = true } label: { label }
        .sheet(isPresented: $presented) {
            SymmetryEncyclopedia(study: study)
                .multilineTextAlignment(.leading)
                .font(.body)
                #if os(macOS) || os(visionOS)
                .frame(minWidth: 430, idealWidth: 880, maxWidth: 960,
                       minHeight: 480, idealHeight: 680, maxHeight: 840)
                #else
                .presentationSizing(.page)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                #endif
                .onAppear { menuActions.begin() }
                .onDisappear { menuActions.end() }
        }
    }
}
