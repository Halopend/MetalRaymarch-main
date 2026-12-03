//
//  RadialProjectionMemo.swift
//  Threshold
//
//  Shared by the macOS and iOS root views.
//

import Foundation

/// Memoizes the radial menu projection per STRUCTURE (route selection, fractal
/// type, transform revision, profile). Building the tree on every body
/// evaluation and scroll tick re-walked NavigationHierarchy, re-decoded
/// transformation-mode/unlock UserDefaults JSON, and re-allocated every node and
/// closure ~90×/s while scrolling a slider. Live VALUES stay live through the
/// node closures, so only structure changes need a rebuild.
///
/// A reference type held in `@State`, so body evaluations and scroll ticks share
/// one built projection without triggering SwiftUI invalidation.
@MainActor
final class RadialProjectionMemo {
    private struct Key: Equatable {
        let currentRoute: AppRoute
        let returnRoute: AppRoute?
        let pinnedRouteIDs: [String]
        let fractalType: FractalModelType
        let transformRevision: Int
        let profile: PlatformProfile
        let allowsCustomScenes: Bool
    }

    private var key: Key?
    private var projection: RadialNavigationProjection?

    func projection(
        appModel: AppModel,
        allowsCustomScenes: Bool = AppModel.allowCustomScenes,
        onActivate: @escaping (AppNavigationTarget) -> Void
    ) -> RadialNavigationProjection {
        let store = appModel.controlStateStore
        let nav = appModel.navigationStore.state
        let key = Key(
            currentRoute: nav.currentRoute,
            returnRoute: nav.returnRoute,
            pinnedRouteIDs: nav.pinnedRouteIDs,
            fractalType: store.fractalType,
            transformRevision: store.spaceWarpStructureRevision,
            profile: appModel.platformProfile,
            allowsCustomScenes: allowsCustomScenes
        )
        if self.key == key, let projection {
            return projection
        }
        let fresh = RadialMenuProjectionFactory.make(
            appModel: appModel,
            allowsCustomScenes: allowsCustomScenes,
            onActivate: onActivate
        )
        self.key = key
        projection = fresh
        return fresh
    }
}
