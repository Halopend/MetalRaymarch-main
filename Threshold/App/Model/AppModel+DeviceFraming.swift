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
    /// The live view of `preset` as this device shows it, or nil when that
    /// scene is not the one on screen (or an animation owns the view).
    func liveDeviceFraming(for preset: FractalPreset, includingQuality: Bool) -> SceneDeviceFraming? {
        guard activeResetPreset?.id == preset.id,
              !renderSettings.isAnimationPlaying,
              !BenchmarkMode.isActive else { return nil }
        return snapshotForSceneEdits(preset).ownFraming(includingQuality: includingQuality)
    }
}
