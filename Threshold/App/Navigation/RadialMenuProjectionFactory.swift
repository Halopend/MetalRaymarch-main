import Foundation

/// Presentation policy for route controls. Touch users get the controls
/// directly; pointer users retain authored section grouping for hover
/// navigation. Both shapes use the same compact overflow destination.
enum RadialRouteLayoutPolicy {
    static let compactItemLimit = 8

    static func children(
        from sections: [RadialNavigationNode],
        flattenSections: Bool
    ) -> [RadialNavigationNode] {
        flattenSections ? sections.flatMap(\.children) : sections
    }
}

/// Produces the universal 2-D radial tree from the same navigation and control
/// catalogs as Finder/full controls. Values remain live through the access
/// service; cache keys contain structure only.
@MainActor
enum RadialMenuProjectionFactory {
    static func make(
        appModel: AppModel,
        allowsCustomScenes: Bool = AppModel.allowCustomScenes,
        featureFlags: UInt64 = 0,
        onActivate: @escaping (AppNavigationTarget) -> Void
    ) -> RadialNavigationProjection {
        let hierarchy = NavigationHierarchy.application(availability: .resolve(
            profile: appModel.platformProfile,
            allowsCustomScenes: allowsCustomScenes,
            includesGestureEditing: true,
            includesMixedRealityScenes: MixedRealitySceneCatalogSettings.includesScenes
        ))
        return RadialNavigationProjection(
            roots: hierarchy.roots.map {
                node($0, appModel: appModel, featureFlags: featureFlags, onActivate: onActivate)
            }
        )
    }

    /// Pins already power the rectangular Quick Access rail. The radial host
    /// renders these separately from its path-driven rings so they remain
    /// reachable while browsing any depth of the menu.
    ///
    /// Pin state is canonicalized by `NavigationStore`, but this also filters
    /// stale and repeated IDs defensively because persisted state can arrive
    /// from an older build or a hand-edited defaults domain.
    static func quickAccessShortcuts(
        pinnedRouteIDs: [String],
        selectedRoute: AppRoute
    ) -> [RadialQuickAccessShortcut] {
        var seenRouteIDs = Set<String>()

        return pinnedRouteIDs.compactMap { id in
            guard let route = AppRoute.route(withStableID: id),
                  seenRouteIDs.insert(route.stableID).inserted else {
                return nil
            }

            return RadialQuickAccessShortcut(
                route: route,
                isSelected: route == selectedRoute
            )
        }
    }

    private static func node(
        _ definition: NavigationHierarchy.Node,
        appModel: AppModel,
        featureFlags: UInt64,
        onActivate: @escaping (AppNavigationTarget) -> Void
    ) -> RadialNavigationNode {
        if definition.isBranch {
            return RadialNavigationNode(
                id: definition.id,
                title: definition.title,
                systemImage: definition.systemImage,
                target: definition.target,
                isSelected: selected(definition.target, in: appModel.navigationStore.state),
                children: definition.children.map {
                    node($0, appModel: appModel, featureFlags: featureFlags, onActivate: onActivate)
                },
                fullControlsAction: { onActivate(definition.target) }
            )
        }

        guard case .route(let route) = definition.target else {
            return actionNode(definition, onActivate: onActivate)
        }

        let key = ControlCatalogProjectionKey(
            profile: appModel.platformProfile,
            route: route,
            presentation: .radial2D,
            fractalType: appModel.controlStateStore.fractalType,
            catalogRevision: ParameterCatalog.catalogRevision,
            transformRevision: appModel.controlStateStore.spaceWarpStructureRevision,
            featureFlags: featureFlags
        )
        var sections = appModel.controlProjectionCache.sections(for: key).compactMap { section -> RadialNavigationNode? in
            let controls = section.controlIDs.compactMap {
                controlNode($0, appModel: appModel, onActivate: onActivate)
            }
            guard !controls.isEmpty else { return nil }
            let sectionID = "\(definition.id).section.\(section.name)"
            return compactBranch(
                id: sectionID,
                title: section.name,
                systemImage: "slider.horizontal.3",
                children: controls,
                fallbackID: "\(sectionID).more",
                fallbackTitle: String(localized: "All \(section.name) Controls"),
                fallbackAction: { onActivate(definition.target) },
                fullControlsAction: { onActivate(definition.target) }
            )
        }
        sections.append(contentsOf: generatedSections(
            for: route,
            appModel: appModel,
            onActivate: onActivate
        ))

        guard !sections.isEmpty else { return actionNode(definition, onActivate: onActivate) }
        let children = RadialRouteLayoutPolicy.children(
            from: sections,
            flattenSections: appModel.platformProfile.platform == .iPadOS
        )
        return RadialNavigationNode(
            id: definition.id,
            title: definition.title,
            systemImage: definition.systemImage,
            target: definition.target,
            isSelected: selected(definition.target, in: appModel.navigationStore.state),
            children: children,
            fullControlsAction: { onActivate(definition.target) },
            compactChildrenLimit: RadialRouteLayoutPolicy.compactItemLimit,
            overflowFallback: RadialOverflowFallback(
                RadialNavigationNode(
                    id: "\(definition.id).more",
                    title: String(localized: "All \(definition.title) Controls"),
                    systemImage: "ellipsis.circle",
                    fallbackAction: { onActivate(definition.target) }
                )
            )
        )
    }

    /// Formula and transform-instance controls are schema/instance authored, so
    /// they remain generated while using stable semantic IDs and the same live
    /// access edge as catalog controls.
    private static func generatedSections(
        for route: AppRoute,
        appModel: AppModel,
        onActivate: @escaping (AppNavigationTarget) -> Void
    ) -> [RadialNavigationNode] {
        switch route {
        case .input(.parameters):
            let store = appModel.controlStateStore
            let nodes = ParameterNodeRegistry.shared
                .formulaBatch(for: store.fractalType)
                .floatNodes
                .map { node in
                    RadialNavigationNode(
                        id: "control.formula.\(node.id)",
                        title: node.name,
                        systemImage: node.icon,
                        slider: RadialSliderBinding(
                            range: node.range,
                            read: { node.readValue(store) },
                            write: { value in
                                store.dispatchParameterOperation(ParameterOperation(
                                    targetID: node.id,
                                    source: .slider,
                                    value: value,
                                    frameIndex: 0,
                                    smoothing: ParameterOperationSmoothing(smoothingTime: 0)
                                ))
                            },
                            format: valueFormatter(for: node.range)
                        )
                    )
                }
            guard !nodes.isEmpty else { return [] }
            return [RadialNavigationNode(
                id: "input.parameters.formula",
                title: "Formula",
                systemImage: "function",
                children: nodes,
                fullControlsAction: { onActivate(.route(route)) }
            )]

        case .shape(.primitives):
            let store = appModel.controlStateStore
            let selected = store.selectedPrimitive
            // One ring per family keeps each ring short as the library grows.
            let nodes = FractalPrimitiveKind.Family.allCases.compactMap { family -> RadialNavigationNode? in
                let members = family.members
                guard let first = members.first else { return nil }
                return RadialNavigationNode(
                    id: "control.primitive.family.\(family.id)",
                    title: family.title,
                    systemImage: first.icon,
                    isSelected: selected.map { $0.family == family } ?? false,
                    children: members.map { primitive in
                        RadialNavigationNode(
                            id: "control.primitive.\(primitive.id)",
                            title: primitive.name,
                            systemImage: primitive.icon,
                            isSelected: selected == primitive,
                            fallbackAction: { store.pushConstructionPrimitive(primitive) }
                        )
                    }
                )
            }
            return [RadialNavigationNode(
                id: "shape.primitives.catalog",
                title: "Primitive",
                systemImage: "cube.transparent",
                children: nodes,
                fullControlsAction: { onActivate(.route(route)) }
            )]

        case .shape(.transformations):
            let store = appModel.controlStateStore
            let defaults = UserDefaults.standard
            let mode = TransformationExperienceMode.decode(
                defaults.string(forKey: TransformationExperienceMode.defaultsKey) ?? ""
            )
            let mappedIDs = TransformationUnlockProgress.runtimeKindIDs(
                from: TransformationUnlockProgress.decode(
                    defaults.string(forKey: TransformationUnlockProgress.defaultsKey) ?? ""
                )
            )
            let nodes = store.spaceWarpStack.enumerated().compactMap { position, operation -> RadialNavigationNode? in
                guard TransformationAccessPolicy.canInteract(
                    withRawKindID: operation.type,
                    mode: mode,
                    mappedIDs: mappedIDs
                ) else { return nil }
                return RadialTransformNodeFactory.branch(
                    for: operation,
                    position: position,
                    read: { id in store.renderSettings?.spaceWarpStack.first { $0.id == id } },
                    update: { id, mutate in store.updateSpaceWarpOp(id: id, mutate) },
                    fullControlsAction: { onActivate(.route(route)) }
                )
            }
            guard !nodes.isEmpty else { return [] }
            return [RadialNavigationNode(
                id: "shape.transformations.instances",
                title: "Transform Stack",
                systemImage: "square.stack.3d.up",
                children: nodes,
                fullControlsAction: { onActivate(.route(route)) }
            )]

        default:
            return []
        }
    }

    private static func actionNode(
        _ definition: NavigationHierarchy.Node,
        onActivate: @escaping (AppNavigationTarget) -> Void
    ) -> RadialNavigationNode {
        RadialNavigationNode(
            id: definition.id,
            title: definition.title,
            systemImage: definition.systemImage,
            target: definition.target,
            fallbackAction: { onActivate(definition.target) }
        )
    }

    /// A menu can stay open across a change of base shape.
    static func sliderBinding(for descriptor: ParameterDescriptor, access: ControlAccessService) -> RadialSliderBinding {
        let id = descriptor.controlID
        let range = descriptor.spec.range
        return RadialSliderBinding(
            range: range,
            read: { access.read(id) ?? range.lowerBound },
            write: { access.write($0, to: id) },
            isEnabled: { access.isAvailable(descriptor) },
            format: valueFormatter(for: range)
        )
    }

    private static func controlNode(
        _ id: ControlID,
        appModel: AppModel,
        onActivate: @escaping (AppNavigationTarget) -> Void
    ) -> RadialNavigationNode? {
        guard let semantic = ParameterCatalog.semanticByID[id] else { return nil }
        switch semantic {
        case .scalar(let descriptor):
            return RadialNavigationNode(
                id: "control.\(id.rawValue)",
                title: descriptor.spec.name.localizedDisplay,
                systemImage: descriptor.spec.icon,
                slider: sliderBinding(for: descriptor, access: appModel.controlAccessService)
            )

        case .toggle(let descriptor):
            let access = appModel.controlAccessService
            guard descriptor.isAvailable(appModel.controlStateStore) else { return nil }
            return RadialNavigationNode(
                id: "control.\(id.rawValue)",
                title: descriptor.name,
                systemImage: descriptor.icon,
                toggle: RadialToggleBinding(
                    read: { access.readToggle(id) ?? false },
                    write: { access.writeToggle($0, to: id) },
                    isEnabled: { descriptor.isAvailable(appModel.controlStateStore) }
                )
            )

        case .action(let descriptor):
            return RadialNavigationNode(
                id: "control.\(id.rawValue)",
                title: descriptor.name,
                systemImage: descriptor.icon,
                fallbackAction: { onActivate(.command(descriptor.command)) }
            )
        }
    }

    private static func selected(_ target: AppNavigationTarget, in state: NavigationState) -> Bool {
        switch target {
        case .workspace(let root):
            return state.currentRoute.workspaceRoot == root
        case .route(let route):
            return state.currentRoute == route
        case .command:
            return false
        }
    }

    private static func compactBranch(
        id: String,
        title: String,
        systemImage: String,
        children: [RadialNavigationNode],
        fallbackID: String,
        fallbackTitle: String,
        fallbackAction: @escaping () -> Void,
        fullControlsAction: @escaping () -> Void
    ) -> RadialNavigationNode {
        RadialNavigationNode(
            id: id,
            title: title,
            systemImage: systemImage,
            children: children,
            fullControlsAction: fullControlsAction,
            compactChildrenLimit: RadialRouteLayoutPolicy.compactItemLimit,
            overflowFallback: RadialOverflowFallback(
                RadialNavigationNode(
                    id: fallbackID,
                    title: fallbackTitle,
                    systemImage: "ellipsis.circle",
                    fallbackAction: fallbackAction
                )
            )
        )
    }

    private static func valueFormatter(for range: ClosedRange<Float>) -> (Float) -> String {
        range.upperBound - range.lowerBound >= 8
            ? { String(format: "%.1f", locale: .current, $0) }
            : { String(format: "%.2f", locale: .current, $0) }
    }
}
