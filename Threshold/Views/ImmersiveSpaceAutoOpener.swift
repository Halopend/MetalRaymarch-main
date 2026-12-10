//
//  ImmersiveSpaceAutoOpener.swift
//  Threshold
//
//  Invisible helper view that listens for
//  `AppModel.requestOpenImmersiveSpaceNotification` and calls
//  `@Environment(\.openImmersiveSpace)` to bring the immersive space up
//  automatically. Mounted inside the menu window so it can react to
//  external-file imports that landed while the user was on the menu — a
//  `.threshfx` import needs the renderer (and therefore the immersive
//  space) to come up so the custom MTLLibrary can be compiled and the
//  imported preset applied.
//
//  This is a no-op on platforms that don't have an immersive space
//  (iOS, macOS) and a no-op when the immersive space is already open.
//

import SwiftUI

struct ImmersiveSpaceAutoOpener: View {
    @Environment(AppModel.self) private var appModel

#if os(visionOS)
    @Environment(\.openImmersiveSpace) private var openImmersiveSpace
#endif

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task {
#if os(visionOS)
                // Profiling/automation: when launched under the Profile
                // scheme's PGO run (`-ThresholdAutoOpenImmersive`), bring the
                // immersive space up once on launch so the optimization
                // profile captures the render path with no manual tap. Done
                // before the `for await` below so it can't race the listener
                // setup. No-op on a normal Run (flag absent).
                if AppModel.autoOpenImmersiveOnLaunch,
                   appModel.immersiveSpaceState == .closed {
                     await autoOpen()
                }

                // Drain a latched request at mount: the notification fires
                // even when this view is NOT mounted (menu window dismissed
                // — the listener dies with it), and `AppModel` remounts this
                // window when the request is queued, so the latch is the
                // reliable path.
                if appModel.isImmersiveSpaceAutoOpenRequested {
                    await autoOpen()
                }

                let notifications = NotificationCenter.default.notifications(
                    named: AppModel.requestOpenImmersiveSpaceNotification
                )
                for await _ in notifications {
                    // The notification fires from `AppModel` whenever a
                    // queued preset is waiting for the renderer. Only act
                    // when the immersive space is fully closed — if it's
                    // already open or mid-transition, ignore this signal.
                    guard appModel.immersiveSpaceState == .closed else { continue }
                    await autoOpen()
                }
#endif
            }
    }

#if os(visionOS)
    /// Bring the immersive space up (and clear the latched request) unless
    /// the user declines.
    private func autoOpen() async {
        guard appModel.immersiveSpaceState == .closed else { return }
        // Never jump into the immersive space ahead of the first-launch
        // intro. The latch is left set, so the request drains when the menu
        // window mounts after the intro completes. (PGO runs are exempt.)
        guard AppModel.hasCompletedIntroOnboarding || AppModel.autoOpenImmersiveOnLaunch else { return }
        appModel.isImmersiveSpaceAutoOpenRequested = false
        appModel.immersiveSpaceState = .inTransition
        let result = await openImmersiveSpace(id: appModel.immersiveSpaceID)
        if case .userCancelled = result {
            appModel.immersiveSpaceState = .closed
            appModel.isImmersiveSpaceAutoOpenRequested = false
        } else if case .error = result {
            appModel.immersiveSpaceState = .closed
            appModel.isImmersiveSpaceAutoOpenRequested = false
        }
        // On `.opened` leave the state as `.inTransition`; the normal
        // `ImmersiveView.onAppear` path flips it to `.open`.
    }
#endif
}
