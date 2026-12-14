import SwiftUI

/// Standalone Shape destination and contextual reader. Examples live here,
/// independently of the user's primitive, transform stack and Learn progress.
struct SymmetryEncyclopedia: View {
    @State private var study: SymmetryStudy
    /// The standalone destination opens on its contents page. A contextual
    /// link opens straight on the entry it names.
    @State private var showsIndex: Bool
    @Environment(\.dismiss) private var dismiss
    private let asSheet: Bool
    private var topic: SymmetryTopic { study.topic }

    init(topic: SymmetryTopic = .symmetry, solid: PlatonicSolid = .tetrahedron,
         reading: SchlafliReading? = nil, asSheet: Bool = false) {
        _study = State(initialValue: SymmetryStudy(topic: topic, solid: solid, reading: reading))
        _showsIndex = State(initialValue: true)
        self.asSheet = asSheet
    }

    init(study: SymmetryStudy) {
        _study = State(initialValue: study)
        _showsIndex = State(initialValue: false)
        asSheet = true
    }

    var body: some View {
        VStack(spacing: 0) {
            navigation
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                  if showsIndex {
                    index
                  } else {
                    article
                        .environment(\.learningReader, $study)
                    RendererNote(topic: topic)
                    Divider()
                    Text("Related concepts", tableName: "Learning").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    VStack(spacing: 0) {
                        ForEach(topic.related, id: \.self) { other in
                            Button {
                                study.open(other)
                            } label: {
                                HStack {
                                    Text(other.title)
                                    Spacer()
                                    Image(systemName: "arrow.forward").imageScale(.small)
                                }
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.tint)
                                .frame(minHeight: Self.hitSize)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                  }
                }
                .font(.callout)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: 490, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity)
            }
            // A related link can be below the fold on a phone. Always open
            // the new entry at its beginning, with fresh illustration state.
            .id(showsIndex ? nil : topic)
            // A link inside an article changes the entry through the binding.
            .onChange(of: topic) { showsIndex = false }
        }
    }

    /// Every entry in reading order.
    private var index: some View {
        VStack(spacing: 0) {
            ForEach(SymmetryTopic.allCases, id: \.self) { entry in
                Button {
                    open(entry)
                } label: {
                    HStack(spacing: 10) {
                        Text(entry.number, format: .number)
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 22, alignment: .trailing)
                        Text(entry.title)
                            .font(.subheadline.weight(.medium))
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.forward").imageScale(.small)
                            .foregroundStyle(.tertiary)
                    }
                    .frame(minHeight: Self.hitSize)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if entry != SymmetryTopic.allCases.last { Divider() }
            }
        }
    }

    private func open(_ entry: SymmetryTopic) {
        study.open(entry)
        showsIndex = false
    }

    #if os(macOS)
    private static let hitSize: CGFloat = 32
    #else
    private static let hitSize: CGFloat = 44
    #endif

    private var navigation: some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                Label(String(localized: "Encyclopedia", table: "Learning"), systemImage: "books.vertical").font(.headline)
                    .lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                Menu {
                    Button {
                        showsIndex = true
                    } label: {
                        Label(String(localized: "Contents", table: "Learning"), systemImage: "list.bullet")
                    }
                    .disabled(showsIndex)
                    Divider()
                    ForEach(SymmetryTopic.allCases, id: \.self) { entry in
                        Button {
                            open(entry)
                        } label: {
                            if entry == topic && !showsIndex { Label(entry.title, systemImage: "checkmark") }
                            else { Text(entry.title) }
                        }
                    }
                } label: {
                    Image(systemName: "list.bullet")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel(Text("Contents", tableName: "Learning"))
                .help(Text("Contents", tableName: "Learning"))
                if asSheet {
                    Button(String(localized: "Done", table: "Learning")) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
            if showsIndex {
                Text("Contents", tableName: "Learning")
                    .font(.title3.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: Self.hitSize)
                    .accessibilityAddTraits(.isHeader)
            } else {
              HStack(spacing: 6) {
                pageButton(topic.previous, icon: "chevron.backward", forward: false)
                VStack(spacing: 2) {
                    Text("\(topic.number) of \(SymmetryTopic.allCases.count)", tableName: "Learning")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Text(topic.title)
                        .font(.title3.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                }
                .frame(maxWidth: .infinity)
                pageButton(topic.next, icon: "chevron.forward", forward: true)
              }
            }
        }
    }

    private func pageButton(_ entry: SymmetryTopic, icon: String, forward: Bool) -> some View {
        Button {
            study.open(entry)
        } label: {
            Image(systemName: icon)
                .font(.headline)
                .frame(width: Self.hitSize, height: Self.hitSize)
                .background(.primary.opacity(0.06), in: Circle())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(forward
            ? Text("Next topic, \(entry.title)", tableName: "Learning")
            : Text("Previous topic, \(entry.title)", tableName: "Learning"))
        .help(entry.title)
    }

    @ViewBuilder
    private var article: some View {
        switch topic {
        case .symmetry:
            TriangleLesson()
        case .building:
            SimplexBuilder { chosen in
                study.simplex = chosen
                study.open(.simplexes)
            }
        case .simplexes:
            SimplexLesson(simplex: $study.simplex)
        case .notation:
            GroupNotationLesson(example: $study.notation)
        case .angles:
            MirrorAngleLesson()
        case .chambers:
            ChamberLesson(solid: $study.solid)
        case .duals:
            DualLesson(solid: $study.solid)
        case .cross:
            CrossPolytopeLesson()
        case .tilings:
            TilingLesson(sample: $study.sample)
        case .coxeter:
            CoxeterLesson(sample: $study.sample)
        }
    }
}
