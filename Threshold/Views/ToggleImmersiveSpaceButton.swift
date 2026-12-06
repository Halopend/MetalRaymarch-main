//
//  ToggleImmersiveSpaceButton.swift
//  MetalProject
//
//  Created by MU on 18/11/24.
//

import SwiftUI

struct ToggleImmersiveSpaceButton: View {
    @Environment(AppModel.self) private var appModel

#if os(visionOS)
    @Environment(\.dismissImmersiveSpace) private var dismissImmersiveSpace
    @Environment(\.openImmersiveSpace) private var openImmersiveSpace
#elseif os(macOS)
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
#endif

    var body: some View {
#if os(visionOS)
        Button {
            Task { @MainActor in
                switch appModel.immersiveSpaceState {
                    case .open:
                        appModel.immersiveSpaceState = .inTransition
                        
                        // Ensure window content is visible BEFORE dismissing immersive space
                        // This prevents the user from seeing an empty window
                        appModel.ensureWindowContentVisible()
                        
                        await dismissImmersiveSpace()
                        // Don't set immersiveSpaceState to .closed because there
                        // are multiple paths to ImmersiveView.onDisappear().
                        // Only set .closed in ImmersiveView.onDisappear().

                    case .closed:
                        appModel.immersiveSpaceState = .inTransition
                        switch await openImmersiveSpace(id: appModel.immersiveSpaceID) {
                            case .opened:
                                // Don't set immersiveSpaceState to .open because there
                                // may be multiple paths to ImmersiveView.onAppear().
                                // Only set .open in ImmersiveView.onAppear().
                                break

                            case .userCancelled, .error:
                                // On error, we need to mark the immersive space
                                // as closed because it failed to open.
                                fallthrough
                            @unknown default:
                                // On unknown response, assume space did not open.
                                appModel.immersiveSpaceState = .closed
                        }

                    case .inTransition:
                        // This case should not ever happen because button is disabled for this case.
                        break
                }
            }
        } label: {
            Text(appModel.immersiveSpaceState == .open ? "Exit" : "Launch")
                .lineLimit(1)
                .minimumScaleFactor(0.9)
                .frame(maxWidth: .infinity, alignment: .center)
        }
        .disabled(appModel.immersiveSpaceState == .inTransition)
        .animation(.none, value: 0)
        .fontWeight(.semibold)
#elseif os(macOS)
        // Toggles the controls between the slide-over sidebar and their own window.
        // The label and action follow both the requested and materialized Window
        // state so rapid detach/merge taps cannot race SwiftUI's scene lifecycle.
        Button {
            if appModel.isControlsWindowOpen || appModel.isControlsWindowRequested {
                appModel.requestControlsWindowDismissal()
                dismissWindow(id: AppModel.controlsWindowID)
            } else {
                appModel.requestControlsWindowPresentation()
                openWindow(id: AppModel.controlsWindowID)
            }
        } label: {
            Text(appModel.isControlsWindowOpen || appModel.isControlsWindowRequested ? "Merge" : "Detach")
                .lineLimit(1)
                .minimumScaleFactor(0.9)
                .frame(maxWidth: .infinity, alignment: .center)
        }
        .animation(.none, value: 0)
        .fontWeight(.semibold)
#else
        Button {
        } label: {
            Text("Detach")
                .lineLimit(1)
                .minimumScaleFactor(0.9)
                .frame(maxWidth: .infinity, alignment: .center)
        }
        .disabled(true)
        .animation(.none, value: 0)
        .fontWeight(.semibold)
#endif
    }
}

/// Layout for the Passthrough switch and the launch window that hosts it.
enum PassthroughToggleMetrics {
    /// Bottom-bar presentation inside the immersive workspace.
    static let bottomBarWidth: CGFloat = 200

    /// Launch-window presentation: the switch row plus its caption.
    static let launchWindowToggleWidth: CGFloat = 320

    /// Launch window width: the switch plus its 30 pt padding on each side.
    static let launchWindowWidth: CGFloat = launchWindowToggleWidth + 60

    /// The launch window never shrinks below this.
    static let launchWindowMinimumWidth: CGFloat = 360
}

#if os(visionOS)
/// Passthrough switch. Off: Immersive — the fractal fills your view and the
/// Digital Crown dials immersion down. On: Mixed — no portal; the fractal
/// floats in the real room over passthrough. Requires visionOS 26
/// (CompositorServices portal render context) — renders nothing earlier.
struct PassthroughToggle: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismissImmersiveSpace) private var dismissImmersiveSpace
    @Environment(\.openImmersiveSpace) private var openImmersiveSpace
    var showsCaption: Bool = true
    /// Bounding-page presentation: an icon tile instead of a switch.
    var asTile: Bool = false

    var body: some View {
        if #available(visionOS 26.0, *) {
            if asTile {
                ControlIconTile(
                    title: "Passthrough",
                    systemImage: "eye",
                    isOn: appModel.immersionStylePreference == .mixed,
                    tint: .cyan
                ) {
                    setPassthrough(appModel.immersionStylePreference != .mixed)
                }
                .disabled(appModel.immersiveSpaceState == .inTransition)
                .help("On: the fractal sits in your room. Off: it fills your view.")
            } else {
            VStack(spacing: 4) {
                Toggle("Passthrough", isOn: Binding(
                    get: { appModel.immersionStylePreference == .mixed },
                    set: { setPassthrough($0) }
                ))
                .toggleStyle(.switch)
                .disabled(appModel.immersiveSpaceState == .inTransition)

                if showsCaption {
                    Text(caption)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            }
        }
    }

    /// Turning Passthrough ON switches the open space to `.mixed` in place.
    /// Turning it OFF does not: an open space that is already Mixed ignores a
    /// selection change back to `.progressive`, so the room stayed visible.
    /// Reopen the space so it is created in the Immersive style.
    private func setPassthrough(_ on: Bool) {
        let wasMixed = appModel.immersionStylePreference == .mixed
        appModel.immersionStylePreference = on ? .mixed : .immersive
        guard wasMixed, !on, appModel.immersiveSpaceState == .open else { return }
        Task { @MainActor in
            appModel.immersiveSpaceState = .inTransition
            appModel.ensureWindowContentVisible()
            await dismissImmersiveSpace()
            // `.closed` is set by the space's teardown; wait for it (bounded).
            for _ in 0..<40 where appModel.immersiveSpaceState != .closed {
                try? await Task.sleep(for: .milliseconds(50))
            }
            appModel.immersiveSpaceState = .inTransition
            switch await openImmersiveSpace(id: appModel.immersiveSpaceID) {
            case .opened: break
            default: appModel.immersiveSpaceState = .closed
            }
        }
    }

    private var caption: String {
        switch appModel.immersionStylePreference {
        case .immersive:
            return "Fills your view. Use the Digital Crown to adjust immersion."
        case .mixed:
            return "Places the fractal in your room."
        }
    }
}

/// Square icon button that reads as an on/off control: filled tint when on.
struct ControlIconTile: View {
    let title: String
    let systemImage: String
    let isOn: Bool
    var tint: Color = .cyan
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.title3)
                    .symbolVariant(isOn ? .fill : .none)
                Text(title)
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 64)
            .foregroundStyle(isOn ? Color.black : Color.primary)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(isOn ? tint.opacity(0.9) : Color.white.opacity(0.08))
            )
            .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: 14, style: .continuous))
            .hoverEffect()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(isOn ? "On" : "Off"))
    }
}

/// Bottom-bar shortcut to the Bounding section (Shape ▸ Bounding). Containment
/// is the natural follow-up to picking an immersion style on Vision Pro —
/// entering Mixed immersion pre-gates the fractal behind the Bounded default,
/// and the Bounding page owns every way to change that (Bounding Shape /
/// Bound to Space) — so the page gets a launch point
/// right beside the switcher instead of sitting two levels deep in the rail.
struct BoundingShortcutButton: View {
    @Environment(AppModel.self) private var appModel

    /// True while any containment system is enabled. Tints the icon cyan (the
    /// accent used across the Bounding page) so the shortcut doubles as a
    /// quiet "is the fractal contained?" indicator.
    private var isContainmentActive: Bool {
        let quality = appModel.controlStateStore.quality
        return quality.boundingSphereSkipEnabled
            || quality.boundToSpaceEnabled
    }

    /// Mirrors the top dock's renderer-readiness gate: control pages target
    /// the live render, and the workspace snaps non-Explore routes back to
    /// Explore until startup warmup completes.
    private var isRendererReady: Bool {
        appModel.immersiveSpaceState == .open
            && appModel.rendererStartupWarmupComplete
    }

    var body: some View {
        Button {
            appModel.navigationStore.select(.shape(.bounding))
        } label: {
            Label {
                Text("Bounding")
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
            } icon: {
                Image(systemName: "circle.dashed")
                    .foregroundStyle(isContainmentActive ? Color.cyan : Color.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .disabled(!isRendererReady)
        .fontWeight(.semibold)
        .help("Open the Bounding section — containment mode, the bounding shape, and Bound to Space.")
        .accessibilityLabel("Bounding controls")
    }
}
#endif
