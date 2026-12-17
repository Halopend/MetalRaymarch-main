import SwiftUI

/// Standalone Shape destination and contextual reader. Examples live here,
/// independently of the user's primitive, transform stack and Learn progress.
struct SymmetryEncyclopedia: View {
    @State private var study: SymmetryStudy
    /// Compact readers open on the contents page unless a link names an entry.
    /// Wider readers show the contents alongside that entry.
    @State private var showsIndex: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    private let asSheet: Bool
    private let showsTitle: Bool
    private var topic: SymmetryTopic { study.topic }

    init(topic: SymmetryTopic = .symmetry, solid: PlatonicSolid = .tetrahedron,
         reading: SchlafliReading? = nil, asSheet: Bool = false, showsTitle: Bool = true) {
        _study = State(initialValue: SymmetryStudy(topic: topic, solid: solid, reading: reading))
        _showsIndex = State(initialValue: true)
        self.asSheet = asSheet
        self.showsTitle = asSheet || showsTitle
    }

    init(study: SymmetryStudy) {
        _study = State(initialValue: study)
        _showsIndex = State(initialValue: false)
        asSheet = true
        showsTitle = true
    }

    /// Measure the reader itself: a large display can still have a narrow inspector.
    struct Layout {
        let width: CGFloat
        let contentsWidth: CGFloat?

        init(available: CGFloat, accessibilityText: Bool) {
            if available >= 700 && !accessibilityText {
                width = min(available, 960)
                contentsWidth = min(width * 0.29, 250)
            } else {
                width = min(available, 620)
                contentsWidth = nil
            }
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let layout = Layout(available: proxy.size.width, accessibilityText: typeSize.isAccessibilitySize)
            let wide = layout.contentsWidth != nil
            let indexOnly = showsIndex && !wide
            HStack(spacing: 0) {
                if let width = layout.contentsWidth {
                    contentsColumn.frame(width: width)
                    Divider()
                }
                VStack(spacing: 0) {
                    if wide {
                        HStack(spacing: 10) {
                            topicHeading(wide: true)
                            pageButton(topic.previous, icon: "chevron.backward", forward: false)
                            pageButton(topic.next, icon: "chevron.forward", forward: true)
                            doneButton
                        }
                        .padding(.horizontal, 24)
                        .padding(.vertical, 12)
                    } else {
                        compactNavigation
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                    }
                    Divider()
                    ScrollView {
                        VStack(alignment: .leading, spacing: wide ? 16 : 12) {
                            if indexOnly {
                                index(sidebar: false)
                            } else {
                                article.environment(\.learningReader, $study)
                                RendererNote(topic: topic)
                                relatedConcepts
                            }
                        }
                        // Body size in every width: the reader is for reading, and the
                        // narrow layout already drops the contents column for room.
                        .font(.body)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, wide ? 24 : 16)
                        .padding(.vertical, wide ? 20 : 14)
                    }
                    // Reset the illustration and reading position only when
                    // opening another article, including via an inline link.
                    .id(indexOnly ? nil : topic)
                }
            }
            .frame(width: layout.width)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onChange(of: wide, initial: true) { _, split in
                if split { showsIndex = false }
            }
            .onChange(of: topic) { showsIndex = false }
        }
    }

    private var contentsColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsTitle {
                readerTitle
                    .padding(.horizontal, 16)
                    .padding(.top, 18)
            }
            Text("Contents", tableName: "Learning")
                .font(showsTitle ? .subheadline.weight(.medium) : .headline)
                .foregroundStyle(showsTitle ? Color.secondary : .primary)
                .padding(.top, showsTitle ? 0 : 18)
                .padding(.horizontal, 16)
                .accessibilityAddTraits(.isHeader)
            ScrollViewReader { proxy in
                ScrollView {
                    index(sidebar: true)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 12)
                }
                .onChange(of: topic, initial: true) { _, current in
                    proxy.scrollTo(current)
                }
            }
        }
        .background(.primary.opacity(0.035))
    }

    private func index(sidebar: Bool) -> some View {
        VStack(spacing: sidebar ? 3 : 0) {
            ForEach(SymmetryTopic.allCases, id: \.self) { entry in
                let selected = sidebar && entry == topic
                Button {
                    open(entry)
                } label: {
                    HStack(spacing: 10) {
                        Text(entry.number, format: .number)
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(selected ? Color.accentColor : .secondary)
                            .frame(minWidth: 22, alignment: .trailing)
                        Text(entry.title)
                            .font(.subheadline.weight(selected ? .semibold : .medium))
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        if !sidebar {
                            Image(systemName: "chevron.forward").imageScale(.small)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.horizontal, sidebar ? 8 : 0)
                    .frame(minHeight: Self.hitSize + (sidebar ? 6 : 0))
                    .background(Color.accentColor.opacity(selected ? 0.16 : 0), in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .id(entry)
                if !sidebar && entry != SymmetryTopic.allCases.last { Divider() }
            }
        }
    }

    private var relatedConcepts: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider().padding(.bottom, 12)
            Text("Related concepts", tableName: "Learning")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.bottom, 4)
            ForEach(topic.related, id: \.self) { other in
                Button {
                    open(other)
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

    private func open(_ entry: SymmetryTopic) {
        study.open(entry)
        showsIndex = false
    }

    #if os(macOS)
    private static let hitSize: CGFloat = 32
    #else
    private static let hitSize: CGFloat = 44
    #endif

    private var readerTitle: some View {
        Label(String(localized: "Encyclopedia", table: "Learning"), systemImage: "books.vertical")
            .font(.headline)
            .lineLimit(1).minimumScaleFactor(0.8)
    }

    @ViewBuilder
    private var doneButton: some View {
        if asSheet {
            Button(String(localized: "Done", table: "Learning")) { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
    }

    private func topicHeading(wide: Bool) -> some View {
        VStack(alignment: wide ? .leading : .center, spacing: 2) {
            Text("\(topic.number) of \(SymmetryTopic.allCases.count)", tableName: "Learning")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Text(topic.title)
                .font(wide ? .title2.weight(.semibold) : .title3.weight(.semibold))
                .multilineTextAlignment(wide ? .leading : .center)
                .accessibilityAddTraits(.isHeader)
        }
        .frame(maxWidth: .infinity, alignment: wide ? .leading : .center)
    }

    private var contentsMenu: some View {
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
    }

    private var compactNavigation: some View {
        VStack(spacing: 4) {
            if showsTitle {
                HStack(spacing: 6) {
                    readerTitle
                    Spacer(minLength: 0)
                    contentsMenu
                    doneButton
                }
            }
            if showsIndex {
                Text("Contents", tableName: "Learning")
                    .font(.title3.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: Self.hitSize)
                    .accessibilityAddTraits(.isHeader)
            } else {
                HStack(spacing: 6) {
                    if !showsTitle { contentsMenu }
                    pageButton(topic.previous, icon: "chevron.backward", forward: false)
                    topicHeading(wide: false)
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
            CrossPolytopeLesson(shape: $study.cross)
        case .cells:
            CellLesson(figure: $study.cellFigure)
        case .cellChambers:
            CellChamberLesson(figure: $study.cellFigure)
        case .tilings:
            TilingLesson(sample: $study.sample)
        case .coxeter:
            CoxeterLesson(sample: $study.sample)
        case .marching:
            MarchingLesson()
        case .lipschitz:
            LipschitzLesson()
        case .normals:
            NormalLightLesson()
        }
    }
}
