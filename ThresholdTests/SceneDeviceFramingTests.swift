//
//  SceneDeviceFramingTests.swift
//  ThresholdTests
//
//  Per-device views: a scene keeps its own camera (and, optionally, quality
//  level) for a device class, opens with it there, and saves camera edits
//  made on that class back into it without moving the shared camera.
//

import Testing
import Foundation
import simd
@testable import Threshold

@Suite("Scene device views: storage, opening and saving")
@MainActor
struct SceneDeviceFramingTests {

    /// A stored scene with a shared camera and both layers filled, as the
    /// app writes it.
    private func storedScene() -> FractalPreset {
        let settings = RenderSettings()
        settings.position = SIMD3<Float>(1, 2, 3)
        settings.targetPosition = SIMD3<Float>(1, 2, 3)
        settings.scale = 1.5
        settings.baseFractalIterations = 8
        settings.baseMaxRaySteps = 97
        return FractalPreset.fromSettings(settings, name: "Shared")
    }

    private let headsetView = SceneDeviceFraming(
        position: SIMD3<Float>(-4, 0.5, 9),
        scale: 0.25,
        worldRotation: simd_quatf(angle: .pi / 3, axis: SIMD3<Float>(0, 1, 0)),
        detailScale: 3
    )

    @Test("A device view round-trips through the file; files without one are unchanged")
    func roundTrip() throws {
        var scene = storedScene()
        scene.setFraming(headsetView, for: .visionPro)
        let decoded = try JSONDecoder().decode(FractalPreset.self, from: JSONEncoder().encode(scene))
        #expect(decoded.framing(for: .visionPro) == headsetView)
        #expect(decoded.framing(for: .mac) == nil)
        #expect(decoded.framedDeviceClasses == [.visionPro])

        let plain = try JSONEncoder().encode(storedScene())
        let object = try #require(JSONSerialization.jsonObject(with: plain) as? [String: Any])
        #expect(object["deviceFraming"] == nil, "no key is written for a scene without device views")
    }

    @Test("A damaged entry is dropped without losing the scene or the other entries")
    func damagedEntry() throws {
        var scene = storedScene()
        scene.setFraming(headsetView, for: .visionPro)
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(scene)) as? [String: Any])
        var framing = try #require(object["deviceFraming"] as? [String: Any])
        framing["iPhone"] = ["position": [0, 0, 0], "scale": -1, "rotation": [0, 0, 0, 1], "detailScale": 1]
        framing["tv"] = ["position": "nonsense"]
        object["deviceFraming"] = framing
        let decoded = try JSONDecoder().decode(FractalPreset.self,
                                               from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.name == "Shared")
        #expect(decoded.framedDeviceClasses == [.visionPro])
    }

    @Test("Opening on the device uses its view in both layers; other devices see the shared view")
    func resolving() throws {
        var scene = storedScene()
        scene.setFraming(headsetView, for: .visionPro)

        let shown = scene.resolved(for: .visionPro)
        #expect(shown.position == headsetView.position)
        #expect(shown.scale == headsetView.scale)
        #expect(shown.detailScale == headsetView.detailScale)
        #expect(shown.sceneState?.geometry.position == headsetView.position)
        #expect(shown.sceneState?.geometry.scale == headsetView.scale)
        #expect(shown.ownFraming(includingQuality: false).matches(headsetView))
        // No quality kept: the scene's own level stays.
        #expect(shown.maxRaySteps == scene.maxRaySteps)
        // Idempotent.
        #expect(shown.resolved(for: .visionPro).ownFraming(includingQuality: true)
                    .matches(shown.ownFraming(includingQuality: true)))

        let onMac = scene.resolved(for: .mac)
        #expect(onMac.position == scene.position)
        #expect(onMac.scale == scene.scale)
    }

    @Test("Applying the opened scene puts the device's camera in the renderer")
    func applying() {
        var scene = storedScene()
        scene.setFraming(headsetView, for: .visionPro)
        let settings = RenderSettings()
        scene.resolved(for: .visionPro).apply(to: settings, includePerformance: false, resetEnvironment: true)
        #expect(settings.targetPosition == headsetView.position)
        #expect(settings.scale == headsetView.scale)
        #expect(settings.targetDetailScale == headsetView.detailScale)
    }

    @Test("Without a device view, a saved capture replaces the shared camera, as before")
    func savingWithoutDeviceView() {
        let scene = storedScene()
        var captured = scene.resolved(for: .iPad)
        captured.applyFraming(headsetView)
        captured.deviceFraming = nil
        let stored = scene.storing(captured, from: .iPad)
        #expect(stored.position == headsetView.position)
        #expect(stored.deviceFraming == nil)
        #expect(stored.name == scene.name)
    }

    @Test("With a device view, a saved capture updates that view and keeps the shared camera")
    func savingWithDeviceView() {
        var scene = storedScene()
        scene.setFraming(headsetView, for: .visionPro)
        var otherView = headsetView
        otherView.position = SIMD3<Float>(7, 7, 7)
        scene.setFraming(otherView, for: .iPhone)

        // The live view on the headset after moving the camera again.
        var captured = scene.resolved(for: .visionPro)
        captured.deviceFraming = nil
        var moved = headsetView
        moved.position = SIMD3<Float>(0, 0, -2)
        moved.detailScale = 6
        captured.applyFraming(moved)

        let stored = scene.storing(captured, from: .visionPro)
        #expect(stored.framing(for: .visionPro)?.matches(moved) == true)
        #expect(stored.framing(for: .iPhone) == otherView)
        #expect(stored.position == scene.position)
        #expect(stored.scale == scene.scale)
        #expect(stored.sceneState?.geometry.position == scene.sceneState?.geometry.position)
        #expect(stored.sceneState?.geometry.detailScale == scene.sceneState?.geometry.detailScale)
    }

    @Test("Quality moves to the device view only when that view keeps a quality level")
    func quality() {
        var scene = storedScene()
        var withQuality = headsetView
        withQuality.quality = SceneDeviceQuality(fractalIterations: 6, maxRaySteps: 68)
        scene.setFraming(withQuality, for: .visionPro)

        let shown = scene.resolved(for: .visionPro)
        #expect(shown.maxRaySteps == 68)
        #expect(shown.sceneState?.quality.baseMaxRaySteps == 68)
        #expect(shown.fractalIterations == 6)

        var captured = shown
        captured.deviceFraming = nil
        captured.applyFraming(SceneDeviceFraming(
            position: withQuality.position, scale: withQuality.scale,
            worldRotation: withQuality.worldRotation, detailScale: withQuality.detailScale,
            quality: SceneDeviceQuality(fractalIterations: 12, maxRaySteps: 150)))
        let stored = scene.storing(captured, from: .visionPro)
        #expect(stored.framing(for: .visionPro)?.quality == SceneDeviceQuality(fractalIterations: 12, maxRaySteps: 150))
        #expect(stored.maxRaySteps == scene.maxRaySteps, "the shared quality is kept")

        // A view without quality leaves the edited quality on the shared scene.
        scene.setFraming(headsetView, for: .visionPro)
        let storedShared = scene.storing(captured, from: .visionPro)
        #expect(storedShared.framing(for: .visionPro)?.quality == nil)
        #expect(storedShared.maxRaySteps == 150)
    }

    @Test("Re-saving an unchanged view writes the same entry")
    func unchangedView() {
        var scene = storedScene()
        scene.setFraming(headsetView, for: .visionPro)
        var captured = scene.resolved(for: .visionPro)
        captured.deviceFraming = nil
        let stored = scene.storing(captured, from: .visionPro)
        #expect(stored.framing(for: .visionPro) == headsetView)
    }

    @Test("Reopened edits carry no device views, so the device view is not applied over them")
    func reopenedEdits() {
        var scene = storedScene()
        scene.setFraming(headsetView, for: .visionPro)
        var edited = scene.resolved(for: .visionPro)
        edited.deviceFraming = nil
        edited.applyFraming(SceneDeviceFraming(position: SIMD3<Float>(5, 5, 5), scale: 2,
                                               worldRotation: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1),
                                               detailScale: 1))
        let reopened = edited.carryingMetadata(from: scene)
        #expect(reopened.deviceFraming == nil)
        #expect(reopened.resolved(for: .visionPro).position == SIMD3<Float>(5, 5, 5))
    }
}
