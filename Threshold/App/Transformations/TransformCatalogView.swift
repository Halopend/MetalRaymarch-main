import SwiftUI

/// These affect ray origins or the folded point rather than consuming stack slots.
enum TransformSpaceSystem: CaseIterable {
    case sphericalInversion, sphereProjection

    var title: String {
        switch self {
        case .sphericalInversion: String(localized: "Spherical Inversion")
        case .sphereProjection: String(localized: "Sphere Projection")
        }
    }

    var icon: String {
        switch self {
        case .sphericalInversion: "rays"
        case .sphereProjection: "circle.dashed"
        }
    }

    var tagline: String {
        switch self {
        case .sphericalInversion: String(localized: "Invert ray origins through a sphere")
        case .sphereProjection: String(localized: "Pull folded points onto a spherical shell")
        }
    }

    func preview(_ display: DisplayConfig) -> TransformPreviewSource {
        switch self {
        case .sphericalInversion:
            .sphericalInversion(radius: display.sphericalInversionRadius)
        case .sphereProjection:
            .sphereProjection(radius: display.sphereProjectionRadius, blend: display.sphereProjectionBlend)
        }
    }

    @MainActor
    func unavailableReason(in cache: ControlStateStore) -> String? {
        switch self {
        case .sphericalInversion:
            return cache.display.sphericalInversionMode == .off ? nil : String(localized: "Already active")
        case .sphereProjection:
            guard cache.fractalType.supports(.sphereProjection) else {
                return String(localized: "Unavailable for this formula")
            }
            return cache.display.sphereProjectionEnabled ? String(localized: "Already active") : nil
        }
    }
}

/// The catalog's headings and chips: the transform families, then the
/// systems that live outside the stack.
enum TransformCatalogSection: Hashable {
    case family(WarpFamily)
    case systems

    static let all: [Self] = WarpFamily.allCases.map(Self.family) + [.systems]

    var title: String {
        switch self {
        case .family(let family): family.title
        case .systems: String(localized: "Global Space Systems")
        }
    }
}

/// One tile. Everything the catalog shows comes from here, so the view
/// holds no knowledge of a particular transform.
enum TransformCatalogEntry: Hashable, Identifiable {
    case kind(SpaceWarpKind)
    case system(TransformSpaceSystem)

    var id: Self { self }

    var title: String {
        switch self {
        case .kind(let kind): kind.displayName
        case .system(let system): system.title
        }
    }

    var tagline: String {
        switch self {
        case .kind(let kind): kind.tagline
        case .system(let system): system.tagline
        }
    }

    var icon: String {
        switch self {
        case .kind(let kind): kind.icon
        case .system(let system): system.icon
        }
    }

    var section: TransformCatalogSection {
        switch self {
        case .kind(let kind): .family(kind.family)
        case .system: .systems
        }
    }

    var previewID: TransformPreviewID {
        switch self {
        case .kind(let kind): .catalog(kind)
        case .system(let system): .system(system)
        }
    }

    static func all(kinds: [SpaceWarpKind]) -> [Self] {
        kinds.map(Self.kind) + TransformSpaceSystem.allCases.map(Self.system)
    }
}

/// What the grid shows for a chip and a search. Text in the search field
/// covers every family and overrides the chip.
struct TransformCatalogListing {
    struct Group: Identifiable {
        let section: TransformCatalogSection
        let entries: [TransformCatalogEntry]
        var id: TransformCatalogSection { section }
    }

    /// Only sections the person can add from.
    let chips: [TransformCatalogSection]
    /// Nil while searching, or when the chosen family has nothing to add.
    let chip: TransformCatalogSection?
    let groups: [Group]
    let query: String

    var entries: [TransformCatalogEntry] { groups.flatMap(\.entries) }
    var showsHeadings: Bool { chip == nil }

    init(entries: [TransformCatalogEntry], chip: TransformCatalogSection?, query: String) {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let chips = TransformCatalogSection.all.filter { section in
            entries.contains { $0.section == section }
        }
        let chip = query.isEmpty ? chip.flatMap { chips.contains($0) ? $0 : nil } : nil
        self.query = query
        self.chips = chips
        self.chip = chip
        groups = chips.compactMap { section in
            if let chip, chip != section { return nil }
            let members = entries.filter {
                $0.section == section && (query.isEmpty
                    || $0.title.localizedCaseInsensitiveContains(query)
                    || section.title.localizedCaseInsensitiveContains(query))
            }
            return members.isEmpty ? nil : Group(section: section, entries: members)
        }
    }

    /// Arrow keys stop at the ends instead of wrapping to another row.
    static func moved(from current: TransformCatalogEntry?, by step: Int,
                      in entries: [TransformCatalogEntry]) -> TransformCatalogEntry? {
        guard let current, let index = entries.firstIndex(of: current) else { return entries.first }
        let target = index + step
        return entries.indices.contains(target) ? entries[target] : current
    }
}

/// Browse without editing the scene. Selecting a tile shows what it does in
/// the footer. Only Add, or a double-click, commits an operation.
struct TransformCatalogView: View {
    let cache: ControlStateStore
    let kinds: [SpaceWarpKind]
    let add: (SpaceWarpKind) -> Bool
    let enable: (TransformSpaceSystem) -> Bool
    /// The library's tabs share a row with the search field.
    var showSaved: Binding<Bool>?
    @Environment(\.dismiss) private var dismiss
    @State private var previews = TransformPreviewSelection()
    @State private var search = ""
    @State private var chip: TransformCatalogSection?
    @State private var selected: TransformCatalogEntry?
    @State private var failed = false
    @State private var columns = 4
    @FocusState private var focus: Field?

    private enum Field { case search, grid }
    private nonisolated static let tileWidth: CGFloat = 92
    private nonisolated static let tileSpacing: CGFloat = 4

    // A catalog tile keeps its sample ID when revisited. Adding an operation
    // always creates a fresh instance in the editor.
    private static let defaults = Dictionary(uniqueKeysWithValues: SpaceWarpKind.allCases.map {
        ($0, TransformPreviewSource.single(SpaceWarpOpValue(kind: $0)))
    })

    private var full: Bool {
        _ = cache.spaceWarpStructureRevision
        return (cache.renderSettings?.spaceWarpStack ?? cache.spaceWarpStack).packedSlotTotal >= Int(kMaxSpaceWarpOps)
    }

    private var entries: [TransformCatalogEntry] { TransformCatalogEntry.all(kinds: kinds) }

    func tabs(_ showSaved: Binding<Bool>) -> Self {
        var copy = self
        copy.showSaved = showSaved
        return copy
    }

    var body: some View {
        let listing = TransformCatalogListing(entries: entries, chip: chip, query: search)
        let comparing = previews.active != nil
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    tabs
                    searchField(listing)
                }
                VStack(alignment: .leading, spacing: 8) {
                    tabs
                    searchField(listing)
                }
            }
            chipBar(listing)
            ZStack(alignment: .top) {
                // Stay mounted under the comparison to keep the scroll position.
                grid(listing)
                    .opacity(comparing ? 0 : 1)
                    .allowsHitTesting(!comparing)
                    .accessibilityHidden(comparing)
                if let active = previews.active {
                    InlineTransformPreview(id: active, selection: previews)
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
            Divider()
            footer
        }
        .onChange(of: search) { _, _ in narrow() }
        .onChange(of: chip) { _, _ in narrow() }
        .onChange(of: selected) { _, _ in
            previews.close()
            failed = false
        }
    }

    /// A tile hidden by the chip or the search no longer owns the footer.
    private func narrow() {
        previews.close()
        let visible = TransformCatalogListing(entries: entries, chip: chip, query: search).entries
        if let selected, !visible.contains(selected) { self.selected = nil }
    }

    @ViewBuilder
    private var tabs: some View {
        if let showSaved {
            TransformLibraryTabs(showSaved: showSaved).fixedSize()
        }
    }

    private func searchField(_ listing: TransformCatalogListing) -> some View {
        TextField("Find a transform", text: $search)
            .textFieldStyle(.roundedBorder)
            .frame(minWidth: 150)
            .focused($focus, equals: .search)
            #if os(macOS)
            .onKeyPress(.downArrow) {
                guard !listing.entries.isEmpty else { return .ignored }
                if selected == nil { selected = listing.entries.first }
                focus = .grid
                return .handled
            }
            #endif
    }

    // MARK: - Chips

    @ViewBuilder
    private func chipBar(_ listing: TransformCatalogListing) -> some View {
        let searching = !listing.query.isEmpty
        Group {
            #if os(iOS)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) { chipButtons(listing, searching: searching) }
            }
            #else
            WrappingFlowLayout(spacing: 6, lineSpacing: 6) { chipButtons(listing, searching: searching) }
            #endif
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Family")
    }

    @ViewBuilder
    private func chipButtons(_ listing: TransformCatalogListing, searching: Bool) -> some View {
        chipButton(nil, title: String(localized: "All"), on: !searching && listing.chip == nil)
        ForEach(listing.chips, id: \.self) { section in
            chipButton(section, title: section.title, on: listing.chip == section)
        }
    }

    private func chipButton(_ section: TransformCatalogSection?, title: String, on: Bool) -> some View {
        #if os(macOS)
        let minimum: CGFloat = 24
        #else
        let minimum: CGFloat = 44
        #endif
        return Button {
            // Choosing a family ends a search, which would otherwise hide the choice.
            search = ""
            chip = section
        } label: {
            Text(title)
                .font(.caption)
                .foregroundStyle(on ? Color.accentColor : Color.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(on ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.14)))
                .overlay(Capsule().strokeBorder(Color.accentColor.opacity(on ? 0.6 : 0)))
                .frame(minHeight: minimum)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: - Grid

    @ViewBuilder
    private func grid(_ listing: TransformCatalogListing) -> some View {
        let visible = listing.entries
        if visible.isEmpty {
            ContentUnavailableView.search(text: listing.query)
                .frame(maxHeight: .infinity)
        } else {
            let stackFull = full
            let item = GridItem(.adaptive(minimum: Self.tileWidth), spacing: Self.tileSpacing, alignment: .top)
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVGrid(columns: [item], alignment: .leading, spacing: Self.tileSpacing) {
                        ForEach(listing.groups) { group in
                            Section {
                                ForEach(group.entries) { entry in
                                    TransformCatalogTile(entry: entry, source: source(entry),
                                                         selected: selected == entry,
                                                         value: reason(entry, stackFull: stackFull) ?? entry.tagline,
                                                         select: { select(entry) },
                                                         add: { commit(entry) })
                                        .id(entry)
                                }
                            } header: {
                                if listing.showsHeadings { heading(group.section.title) }
                            }
                        }
                    }
                    .onGeometryChange(for: Int.self) {
                        Int(($0.size.width + Self.tileSpacing) / (Self.tileWidth + Self.tileSpacing))
                    } action: { columns = max(1, $0) }
                }
                #if os(macOS)
                .focusable()
                .focusEffectDisabled()
                .focused($focus, equals: .grid)
                .onMoveCommand { direction in
                    let step = switch direction {
                    case .left: -1
                    case .right: 1
                    case .up: -columns
                    case .down: columns
                    @unknown default: 0
                    }
                    guard step != 0,
                          let next = TransformCatalogListing.moved(from: selected, by: step, in: visible)
                    else { return }
                    selected = next
                    proxy.scrollTo(next)
                }
                #endif
            }
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 6)
            .accessibilityAddTraits(.isHeader)
    }

    private func source(_ entry: TransformCatalogEntry) -> TransformPreviewSource {
        switch entry {
        case .kind(let kind): Self.defaults[kind] ?? .single(SpaceWarpOpValue(kind: kind))
        case .system(let system): system.preview(cache.display)
        }
    }

    /// The systems sit outside the stack, so a full stack leaves them addable.
    private func reason(_ entry: TransformCatalogEntry, stackFull: Bool) -> String? {
        switch entry {
        case .kind:
            stackFull ? String(localized: "Stack full. Remove a transformation to free a slot.") : nil
        case .system(let system):
            system.unavailableReason(in: cache)
        }
    }

    private func select(_ entry: TransformCatalogEntry) {
        selected = entry
        #if os(macOS)
        focus = .grid
        #endif
    }

    private func commit(_ entry: TransformCatalogEntry) {
        guard reason(entry, stackFull: full) == nil else { return }
        let added = switch entry {
        case .kind(let kind): add(kind)
        case .system(let system): enable(system)
        }
        if added {
            dismiss()
        } else {
            selected = entry
            failed = true
        }
    }

    // MARK: - Footer

    @ViewBuilder
    private var footer: some View {
        if let entry = selected {
            let reason = reason(entry, stackFull: full)
            HStack(spacing: 12) {
                TransformThumbnail(id: entry.previewID, selection: previews, title: entry.title,
                                   source: source(entry), side: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.title).font(.body.weight(.semibold))
                    Text(failed ? String(localized: "This transformation is no longer available.")
                         : reason ?? entry.tagline)
                        .font(.callout).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Add") { commit(entry) }
                    .buttonStyle(.bordered)
                    .fixedSize()
                    .keyboardShortcut(.defaultAction)
                    .accessibilityLabel("Add \(entry.title)")
                    .disabled(reason != nil)
            }
            .frame(minHeight: 52)
        } else {
            Text("Select a transform to see what it does.")
                .font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        }
    }
}

/// Its own view so the pointer entering one tile redraws only that tile.
private struct TransformCatalogTile: View {
    let entry: TransformCatalogEntry
    let source: TransformPreviewSource
    let selected: Bool
    let value: String
    let select: () -> Void
    let add: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: select) {
            VStack(spacing: 4) {
                TransformIconPreview(icon: entry.icon, source: source, hovering: hovering, selected: selected)
                Text(entry.title)
                    .font(.caption)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 2)
            .frame(maxWidth: .infinity, alignment: .top)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(selected ? 0.18 : 0)))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor.opacity(selected ? 0.6 : 0)))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .simultaneousGesture(TapGesture(count: 2).onEnded(add))
        .accessibilityLabel(entry.title)
        .accessibilityValue(value)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityAction(named: "Add", add)
    }
}
