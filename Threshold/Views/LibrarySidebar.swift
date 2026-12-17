//
//  LibrarySidebar.swift
//  Threshold
//
//  Folder-derived navigation for the browse surface. The catalog is pure and
//  testable — it turns a `LibraryIndex` into rows; the view only renders them.
//

import Foundation

/// A selectable sidebar row.
enum LibrarySidebarSelection: Hashable, Sendable {
    /// The library root — every item of that kind.
    case all(LibraryItemKind)
    /// A folder-derived category.
    case category(LibraryItemKind, path: [String])
    /// Every item of `kind` carrying a tag the user moved into the sidebar.
    case tag(LibraryItemKind, String)

    var kind: LibraryItemKind {
        switch self {
        case .all(let kind), .category(let kind, _), .tag(let kind, _): return kind
        }
    }

    /// The sidebar tag this selection narrows to; nil = no tag row selected.
    var sidebarTag: String? {
        if case .tag(_, let tag) = self { return tag }
        return nil
    }

}

extension LibrarySidebarSelection {
    /// Explore's selection as its three stored values (kind, folder path, tag).
    /// A stored tag that is no longer pinned to the sidebar falls back to All.
    static func stored(kindRaw: String, categoryRaw: String?, tagRaw: String?,
                       sidebarTagsRaw: String) -> LibrarySidebarSelection {
        let kind = LibraryItemKind(rawValue: kindRaw) ?? .scene
        if let tagRaw, SceneTagging.contains(SceneTagging.decodeSidebarTags(sidebarTagsRaw), tag: tagRaw) {
            return .tag(kind, tagRaw)
        }
        guard let categoryRaw, !categoryRaw.isEmpty else { return .all(kind) }
        return .category(kind, path: categoryRaw.components(separatedBy: "/"))
    }

    var storedCategory: String? {
        if case .category(_, let path) = self { return path.joined(separator: "/") }
        return nil
    }

    /// Identifies this row where the library is presented as hierarchy nodes.
    var railNodeID: String {
        switch self {
        case .all(let kind): return "library.\(kind.rawValue).all"
        case .category(let kind, let path): return "library.\(kind.rawValue).folder.\(path.joined(separator: "/"))"
        case .tag(let kind, let tag): return "library.\(kind.rawValue).tag.\(tag)"
        }
    }
}

/// A tag shown as a sidebar row, with how many items of the section carry it.
struct LibraryTagCategory: Hashable, Sendable {
    let name: String
    let count: Int
}

/// One row: an "All" row or a folder category.
struct LibrarySidebarRow: Identifiable, Hashable, Sendable {
    let selection: LibrarySidebarSelection
    let title: String
    let icon: String
    /// Nesting depth; 0 for "All" and top-level categories.
    let depth: Int
    /// Items in this row.
    let itemCount: Int?

    var id: LibrarySidebarSelection { selection }

    var isAll: Bool {
        if case .all = selection { return true }
        return false
    }

}

/// Every row for one content kind.
struct LibrarySidebarSection: Identifiable, Hashable, Sendable {
    let kind: LibraryItemKind
    let rows: [LibrarySidebarRow]

    var id: String { kind.rawValue }
}

enum LibrarySidebarCatalog {

    /// "All", then any tags moved into the sidebar, then every folder
    /// category for `kind`, depth-first and indented.
    static func section(
        kind: LibraryItemKind,
        index: LibraryIndex,
        allItemCount: Int? = nil,
        tagCategories: [LibraryTagCategory] = []
    ) -> LibrarySidebarSection {
        var rows: [LibrarySidebarRow] = [
            LibrarySidebarRow(
                selection: .all(kind),
                title: String(localized: "All \(kind.displayName)"),
                icon: "square.grid.2x2",
                depth: 0,
                // Callers pass the browse catalog's count when they have it, so
                // "All" agrees with tag rows that also count built-in scenes.
                itemCount: allItemCount ?? index.items(kind).count
            )
        ]
        // Tags the user moved out of the tag strip, before the folders.
        for category in tagCategories {
            rows.append(LibrarySidebarRow(
                selection: .tag(kind, category.name),
                title: category.name,
                icon: "tag",
                depth: 0,
                itemCount: category.count
            ))
        }
        append(index.categories(kind), kind: kind, depth: 0, into: &rows)
        return LibrarySidebarSection(kind: kind, rows: rows)
    }

    /// True when `item` belongs under a *library* selection. A category row
    /// matches its whole subtree, so picking "Caverns" also shows
    /// "Caverns/Ice Caves".
    static func matches(_ item: LibraryIndexItem, selection: LibrarySidebarSelection) -> Bool {
        switch selection {
        case .all(let kind):
            return item.kind == kind
        case .category(let kind, let path):
            return item.kind == kind && item.isUnder(path)
        case .tag(let kind, _):
            // Index items carry no tags; the grid applies the tag.
            return item.kind == kind
        }
    }

    private static func append(
        _ categories: [LibraryCategory],
        kind: LibraryItemKind,
        depth: Int,
        into rows: inout [LibrarySidebarRow]
    ) {
        for category in categories {
            rows.append(LibrarySidebarRow(
                selection: .category(kind, path: category.path),
                title: category.name,
                icon: "folder",
                depth: depth,
                itemCount: category.itemCount
            ))
            append(category.children, kind: kind, depth: depth + 1, into: &rows)
        }
    }
}
