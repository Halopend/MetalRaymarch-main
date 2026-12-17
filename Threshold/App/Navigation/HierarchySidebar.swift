import SwiftUI

// A side bar presentation of `NavigationHierarchy`: the tree is a vertical
// rail that expands level by level in place, and the open destination pops
// out beside it. Both views consume hierarchy nodes only, so any level of the shared
// tree (and any host) can be presented this way without redefining labels,
// routes, or ordering.

extension NavigationHierarchy {
    /// The root node that owns `route`: its workspace, or the utility whose
    /// destination it is (any Settings page belongs to the Settings utility).
    func root(for route: AppRoute) -> Node? {
        if let workspace = route.workspaceRoot {
            return node(withID: Self.rootID(for: workspace))
        }
        return utilityRoots.first { node in
            guard case .route(let candidate) = node.target else { return false }
            switch (candidate, route) {
            case (.settings, .settings): return true
            default: return candidate == route
            }
        }
    }
}

/// The hierarchy as a vertical icon rail. Idle, the top-level nodes float
/// over the artwork with no surface of their own. Opening one replaces them
/// with that node, its next level (and so on down `selectedPath`) and a Back
/// button, on a background.
struct HierarchyRail: View {
    /// Vertical for a side bar; horizontal lays the top level out as a bar.
    var axis: Axis = .vertical
    /// Top-level nodes; groups are separated by a divider (workspaces above
    /// utilities).
    let groups: [[NavigationHierarchy.Node]]
    /// IDs of the open nodes, top level first. Empty when nothing is open.
    let selectedPath: [String]
    let onActivate: (NavigationHierarchy.Node) -> Void
    /// Leaves the open node for the top level.
    let onBack: () -> Void

    static let itemWidth: CGFloat = 60
    /// Height of the horizontal bar: a top-level row plus the bar's own padding.
    static let barHeight: CGFloat = 44 + 8

    @ViewBuilder
    var body: some View {
        if axis == .horizontal {
            items
        } else {
            verticalBody
        }
    }

    private var verticalBody: some View {
        ViewThatFits(in: .vertical) {
            items
            // Too tall once expanded: scroll, keeping the destination in view.
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) { items }
                    .onAppear { proxy.scrollTo(selectedPath.last, anchor: .center) }
                    .onChange(of: selectedPath) { _, path in
                        withAnimation(.easeInOut(duration: 0.2)) {
                            proxy.scrollTo(path.last, anchor: .center)
                        }
                    }
            }
        }
        .frame(width: Self.itemWidth + 8)
    }

    /// The top-level node that is open, if any.
    private var openRoot: NavigationHierarchy.Node? {
        guard let id = selectedPath.first else { return nil }
        return groups.lazy.flatMap { $0 }.first { $0.id == id }
    }

    @ViewBuilder
    private var items: some View {
        if let openRoot {
            // Drilled in: the other top-level nodes step aside. The open
            // node heads the group, and Back sits below it with the node's
            // contents, so what you are inside reads apart from what is in it.
            let showsChildren = openRoot.children.count > 1
            VStack(spacing: 2) {
                row(openRoot, depth: 0, isOpen: true, showsChildren: showsChildren)
                Capsule()
                    .fill(Color.primary.opacity(0.18))
                    .frame(width: Self.itemWidth - 20, height: 1)
                backRow
                if showsChildren {
                    ForEach(openRoot.children) { child in
                        branch(child, depth: 1)
                    }
                }
            }
            .padding(.vertical, 4)
            .frame(width: Self.itemWidth + 4)
            .controlPanelSurface(in: RoundedRectangle(cornerRadius: 18, style: .continuous),
                                 system: Material.regular)
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.3), radius: 8, y: 3)
            .padding(.vertical, 4)
        } else {
            let isBar = axis == .horizontal
            let layout = isBar ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 2))
            layout {
                ForEach(Array(groups.enumerated()), id: \.offset) { index, nodes in
                    if index > 0, !nodes.isEmpty {
                        Capsule()
                            .fill(Color.primary.opacity(0.35))
                            .frame(width: isBar ? 1 : Self.itemWidth - 24,
                                   height: isBar ? 26 : 1)
                            .padding(isBar ? .horizontal : .vertical, 3)
                            .shadow(color: .black.opacity(0.6), radius: 2)
                    }
                    ForEach(nodes) { node in
                        branch(node, depth: 0)
                    }
                }
            }
            .padding(isBar ? .horizontal : .vertical, 6)
            .controlPanelSurface(in: RoundedRectangle(cornerRadius: 20, style: .continuous),
                                 system: Material.ultraThin, systemOpacity: 0.7)
            .padding(.vertical, 4)
        }
    }

    private var backRow: some View {
        Button(action: onBack) {
            VStack(spacing: 2) {
                Image(systemName: "chevron.backward")
                    .font(.system(size: 15, weight: .bold))
                    .frame(height: 20)
                Text("Back")
                    .font(.system(size: 9.5, weight: .semibold))
            }
            .frame(width: Self.itemWidth, height: 44)
            .foregroundStyle(Color.primary.opacity(0.9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Back")
        .accessibilityHint("Returns to all sections.")
    }

    /// A node and, while it is open, its children beneath it.
    private func branch(_ node: NavigationHierarchy.Node, depth: Int) -> AnyView {
        let isOpen = depth < selectedPath.count && selectedPath[depth] == node.id
        // A single child is the node's own page, not a choice.
        let showsChildren = isOpen && node.children.count > 1
        return AnyView(VStack(spacing: 2) {
            row(node, depth: depth, isOpen: isOpen, showsChildren: showsChildren)
            if showsChildren {
                ForEach(node.children) { child in
                    branch(child, depth: depth + 1)
                }
            }
        })
    }

    private func row(
        _ node: NavigationHierarchy.Node,
        depth: Int,
        isOpen: Bool,
        showsChildren: Bool
    ) -> some View {
        let isTopLevel = depth == 0
        // The deepest open node is the destination on show.
        let isDestination = isOpen && !showsChildren
        return Button {
            onActivate(node)
        } label: {
            VStack(spacing: isTopLevel ? 2 : 1) {
                Image(systemName: node.systemImage)
                    .font(.system(size: isTopLevel ? 16 : 13, weight: .semibold))
                    .frame(height: isTopLevel ? 20 : 16)
                Text(node.title)
                    .font(.system(size: isTopLevel ? 9.5 : 9, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .frame(minWidth: axis == .horizontal ? 30 : nil,
                   idealWidth: Self.itemWidth - (isTopLevel ? 0 : 6),
                   maxWidth: Self.itemWidth - (isTopLevel ? 0 : 6))
            .frame(height: isTopLevel ? 44 : 38)
            // Only the destination reads as selected; an open node above it
            // is a heading for its children.
            .foregroundStyle(isDestination ? AnyShapeStyle(Color.accentColor)
                             : AnyShapeStyle(Color.primary.opacity(showsChildren ? 0.55 : (isTopLevel ? 0.95 : 0.72))))
            // Idle nodes sit directly on the artwork.
            .shadow(color: .black.opacity(isOpen || !isTopLevel ? 0 : 0.75), radius: 3, y: 1)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(isDestination && !isTopLevel ? Color.accentColor.opacity(0.2) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id(node.id)
        .accessibilityLabel(node.title)
        .navigationActivityBadge(for: node.target)
        .accessibilityAddTraits(isDestination ? .isSelected : (showsChildren ? .isHeader : []))
    }
}

/// The floating surface a rail node pops out into. The content decides how to
/// present the node's own children (its next hierarchy level) and controls.
struct HierarchyPopout<Content: View>: View {
    private var placement = HandedControlPlacement()
    /// The open nodes, top level first; the last one is the destination.
    let path: [NavigationHierarchy.Node]
    let onClose: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            HandedControlRow(spacing: 8) {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .frame(width: 32, height: 32)
                        .background(Color.secondary.opacity(0.16), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Close \(path.first?.title ?? String(localized: "controls"))"))
            } details: {
                Label(path.map(\.title).joined(separator: " › "),
                      systemImage: path.last?.systemImage ?? "square")
                    .font(.headline)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, placement.isLeading ? 10 : 16)
            .padding(.trailing, placement.isLeading ? 16 : 10)
            .padding(.vertical, 8)

            Divider()

            content
        }
        .controlPanelSurface(in: RoundedRectangle(cornerRadius: 22, style: .continuous),
                             system: Material.regular)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.3), radius: 16, y: 6)
    }
}
