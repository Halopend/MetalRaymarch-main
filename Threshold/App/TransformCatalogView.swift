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

/// Browse without editing the scene. A thumbnail opens the same interactive
/// comparison as Saved Groups. Only the Add button commits an operation.
struct TransformCatalogView: View {
    let cache: ControlStateStore
    let kinds: [SpaceWarpKind]
    let add: (SpaceWarpKind) -> Bool
    let enable: (TransformSpaceSystem) -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var previews = TransformPreviewSelection()
    @State private var search = ""
    @State private var failed = false

    // A catalog row keeps its sample ID when revisited. Adding an operation
    // always creates a fresh instance in the editor.
    private static let defaults = Dictionary(uniqueKeysWithValues: SpaceWarpKind.allCases.map {
        ($0, TransformPreviewSource.single(SpaceWarpOpValue(kind: $0)))
    })

    private var full: Bool {
        _ = cache.spaceWarpStructureRevision
        return (cache.renderSettings?.spaceWarpStack.count ?? cache.spaceWarpStack.count) >= Int(kMaxSpaceWarpOps)
    }

    var body: some View {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let visible = kinds.filter {
            query.isEmpty || $0.displayName.localizedCaseInsensitiveContains(query)
                || $0.family.title.localizedCaseInsensitiveContains(query)
        }
        let systems = TransformSpaceSystem.allCases.filter {
            query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)
                || "Global Space Systems".localizedCaseInsensitiveContains(query)
        }
        let stackFull = full
        VStack(alignment: .leading, spacing: 10) {
            TextField("Find a transform", text: $search)
                .textFieldStyle(.roundedBorder)
                .onChange(of: search) { _, _ in previews.close() }
            if stackFull {
                Text("Stack full. Remove a transformation to free a slot.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if failed {
                Text("This transformation is no longer available.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if visible.isEmpty && systems.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                TransformPreviewScroll {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(WarpFamily.allCases, id: \.self) { family in
                            let members = visible.filter { $0.family == family }
                            if !members.isEmpty {
                                heading(family.title)
                                ForEach(members) { kind in
                                    if let source = Self.defaults[kind] {
                                        row(id: .catalog(kind), title: kind.displayName, tagline: kind.tagline,
                                            source: source, disabled: stackFull) { add(kind) }
                                    }
                                }
                            }
                        }
                        if !systems.isEmpty {
                            heading(String(localized: "Global Space Systems"))
                            ForEach(systems, id: \.self) { system in
                                let reason = system.unavailableReason(in: cache)
                                row(id: .system(system), title: system.title, tagline: reason ?? system.tagline,
                                    source: system.preview(cache.display), disabled: reason != nil) {
                                    enable(system)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.top, 4)
    }

    private func row(id: TransformPreviewID, title: String, tagline: String, source: TransformPreviewSource,
                     disabled: Bool, action: @escaping () -> Bool) -> some View {
        VStack(spacing: 7) {
            HStack(spacing: 12) {
                TransformThumbnail(id: id, selection: previews, title: title, source: source, side: 54)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.body.weight(.semibold))
                    Text(tagline).font(.callout).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Add") {
                    if action() { dismiss() } else { failed = true }
                }
                .buttonStyle(.bordered)
                .fixedSize()
                .accessibilityLabel("Add \(title)")
                .disabled(disabled)
            }
            InlineTransformPreview(id: id, selection: previews)
        }
    }
}
