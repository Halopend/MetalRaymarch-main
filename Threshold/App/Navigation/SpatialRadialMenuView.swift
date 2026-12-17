#if os(visionOS)
  import Observation
  import RealityKit
  import Spatial
  import SwiftUI

  @MainActor
  @Observable
  final class SpatialRadialMenuModel {
    private(set) var navigation = SpatialRadialNavigationState()
    private(set) var hierarchy = NavigationHierarchy.application(
      availability: .resolve(
        profile: .current,
        allowsCustomScenes: AppModel.allowCustomScenes,
        includesGestureEditing: true,
        includesMixedRealityScenes: MixedRealitySceneCatalogSettings.includesScenes
      )
    )
    private(set) var pendingActivationID: String?
    private(set) var gestureMap: SpatialGestureMapSnapshot?
    private(set) var presentationMode: SpatialRadialPresentationMode = .navigation
    private(set) var statusMessage: String?
    var rotation: Float = 0

    var isShowingQuickControls: Bool { presentationMode == .quickControls }
    var isShowingGestureMap: Bool { presentationMode == .gestureMap }

    @ObservationIgnored private var activationHandler: ((String) -> Void)?
    @ObservationIgnored private var activationOwner: UUID?
    @ObservationIgnored private var revealControlsHandler: (() -> Void)?
    @ObservationIgnored private var dismissHandler: (() -> Void)?

    var visibleNodes: [NavigationHierarchy.Node] {
      isShowingQuickControls || isShowingGestureMap
        ? []
        : navigation.visibleNodes(in: hierarchy)
    }

    var currentTitle: String {
      if isShowingQuickControls { return AppRoute.quickToggles.title }
      if isShowingGestureMap { return String(localized: "Gesture Map") }
      return navigation.currentBranch(in: hierarchy)?.title ?? String(localized: "Spatial Controls")
    }

    var canGoBack: Bool {
      isShowingQuickControls || isShowingGestureMap || navigation.canGoBack
    }

    var guidance: String {
      if isShowingQuickControls {
        return String(localized: "Pinch a tile to toggle · center to go back")
      }
      if isShowingGestureMap {
        return String(localized: "Pinch a shortcut to follow it · center to go back")
      }
      if navigation.canGoBack {
        return String(localized: "Pinch a section · center to go back")
      }
      return String(localized: "Pinch a section · center to close")
    }

    func configureHierarchy() {
      hierarchy = NavigationHierarchy.application(
        availability: .resolve(
          profile: .current,
          allowsCustomScenes: AppModel.allowCustomScenes,
          includesGestureEditing: true,
          includesMixedRealityScenes: MixedRealitySceneCatalogSettings.includesScenes
        )
      )
    }

    func prepare(
      focusing nodeID: String?,
      gestureMap: SpatialGestureMapSnapshot? = nil
    ) {
      configureHierarchy()
      if nodeID == "utility.quickToggles" {
        presentationMode = .quickControls
      } else if nodeID == "utility.gestures", gestureMap != nil {
        presentationMode = .gestureMap
      } else {
        presentationMode = .navigation
      }
      if isShowingQuickControls || isShowingGestureMap {
        navigation.reset()
      } else {
        navigation.focus(nodeID: nodeID, in: hierarchy)
      }
      self.gestureMap = gestureMap
      statusMessage = nil
      rotation = 0
    }

    func select(_ node: NavigationHierarchy.Node) {
      if node.id == "utility.quickToggles" {
        navigation.reset()
        presentationMode = .quickControls
        statusMessage = nil
        rotation = 0
        return
      }
      if node.id == "utility.gestures", gestureMap != nil {
        navigation.reset()
        presentationMode = .gestureMap
        statusMessage = nil
        rotation = 0
        return
      }
      switch navigation.select(nodeID: node.id, in: hierarchy) {
      case .navigated:
        rotation = 0
      case .activate(let nodeID):
        pendingActivationID = nodeID
        revealControlsHandler?()
        schedulePendingActivationDelivery()
        dismiss()
      case .ignored:
        break
      }
    }

    func installActivationHandler(owner: UUID, _ handler: @escaping (String) -> Void) {
      activationOwner = owner
      activationHandler = handler
      schedulePendingActivationDelivery()
    }

    func removeActivationHandler(owner: UUID) {
      guard activationOwner == owner else { return }
      activationOwner = nil
      activationHandler = nil
    }

    func dismiss() {
      dismissHandler?()
    }

    /// Activation handlers are installed from SwiftUI lifecycle callbacks. Deliver
    /// pending navigation after that update transaction has completed so route
    /// mutation never occurs while SwiftUI is evaluating the menu window.
    private func schedulePendingActivationDelivery() {
      Task { @MainActor [weak self] in
        await Task.yield()
        self?.deliverPendingActivationIfPossible()
      }
    }

    private func deliverPendingActivationIfPossible() {
      guard let pendingActivationID, let activationHandler else { return }
      self.pendingActivationID = nil
      activationHandler(pendingActivationID)
    }
  }
#endif
