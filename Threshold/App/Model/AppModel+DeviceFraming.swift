//
//  AppModel+DeviceFraming.swift
//  Threshold
//
//  Per-device views: a scene can open with its own camera position, rotation,
//  scale and zoom (and, optionally, quality level) on each device class. The
//  stored form lives in `FractalPreset.deviceFraming`; this file decides which
//  class this device is and captures the live view for the Edit Scene sheet.
//
//  Load: `applyLoadedScene` applies `preset.resolved(for: .current)`.
//  Save: snapshots are stored with `storing(_:from:)`, which sends the camera
//  to this device's own view when it has one and keeps the shared camera.
//

import Foundation
#if os(iOS)
import UIKit
#endif

extension SceneDeviceClass {
    /// The class of the device this build runs on.
    @MainActor static var current: SceneDeviceClass {
        #if os(macOS)
        return .mac
        #elseif os(visionOS)
        return .visionPro
        #else
        return UIDevice.current.userInterfaceIdiom == .phone ? .iPhone : .iPad
        #endif
    }
}

extension AppModel {
    /// Square the view to the shape's nearest axis and put its origin dead
    /// ahead, keeping depth and zoom.
    func centerView() {
        controlStateStore.liveWorldRotation = renderSettings.centerView()
    }

    /// Saves `preset` with its camera squared to the nearest axis and centred.
    /// If the scene is open, the live view and its reset point follow, so the
    /// change does not count as an edit.
    func snapSceneCameraToAxis(_ preset: FractalPreset) {
        let saved = (libraryScene(preset.id) ?? preset).snappingCameraToAxis()
        if case .failed(let detail) = presetManager.updatePreset(saved) {
            errorReporter.report(.preset(.saveFailed(String(localized: "Could not save \(preset.name): \(detail)"))))
            return
        }
        guard editingScene?.source.id == preset.id, !renderSettings.isAnimationPlaying else { return }
        centerView()
        editingScene?.source = saved
        if let baseline = editingScene?.baseline {
            editingScene?.baseline = baseline.snappingCameraToAxis()
        }
        if let reset = activeResetPreset, reset.id == preset.id {
            restoreActiveResetPreset(reset.snappingCameraToAxis())
        }
    }

    /// The live view of `preset` as this device shows it, or nil when that
    /// scene is not the one on screen (or an animation owns the view).
    func liveDeviceFraming(for preset: FractalPreset, includingQuality: Bool) -> SceneDeviceFraming? {
        guard activeResetPreset?.id == preset.id,
              !renderSettings.isAnimationPlaying,
              !BenchmarkMode.isActive else { return nil }
        return snapshotForSceneEdits(preset).ownFraming(includingQuality: includingQuality)
    }
}
