//
//  AppModelSupportTypes.swift
//  Threshold
//
//  Observable containers and value types owned by AppModel, moved out of
//  AppModel.swift unchanged.
//

import SwiftUI
import ARKit
import CoreGraphics
import Synchronization

struct FormulaEditorSeed {
    let formula: EmbeddedFormula
    let activatesImmediately: Bool
}

/// High-frequency render metrics isolated from AppModel to avoid
/// broad observation invalidation on every FPS update.
@MainActor
@Observable
final class RenderMetrics {
    var fps: Double = 0

    /// Rolling presentation-gap percentiles from CAMetalDrawable callbacks.
    /// These include CPU stalls, GPU overruns, and drawable starvation that a
    /// render-callback FPS average would hide.
    var frameGapP95Ms: Double = 0
    var frameGapP99Ms: Double = 0
    var maximumFrameGapMs: Double = 0
    var hitchCount: Int = 0

    /// Smoothed GPU time per frame in milliseconds (Mac fragment path). Unlike
    /// `fps`, which is quantized by vsync (60 → 30 → 20…), this is continuous, so
    /// it reveals whether an acceleration setting actually reduced GPU cost even
    /// when the frame rate is pinned to a refresh-rate step. 0 = not yet measured.
    var gpuFrameMs: Double = 0

    // In-headset render diagnostics, updated from the render loop only when a
    // value changes. Lets the user confirm the actual drawable resolution and
    // the runtime render quality the compositor granted (see
    // Renderer.publishRenderDiagnostics).
    var drawableWidth: Int = 0
    var drawableHeight: Int = 0
    var renderQuality: Float = 0      // current target, driven by the resolution slider
    var foveationEnabled: Bool = false
    var renderPath: String = "—"
    /// Active Mac presentation path. Updated only when the renderer switches
    /// between native rendering and a MetalFX scaler.
    var upscalerPath: String = "—"

    /// Compute-path foveation rate-map decode dimensions (eye 0): physical texture
    /// size, rate-map screen size, and the per-eye viewport (size@origin), plus
    /// whether physical == drawable (the rateMapValid gate). Surfaced in-app so the
    /// decode that drives the compute ray reconstruction can be read on-device
    /// (console print() isn't visible untethered). "—" until a compute frame runs.
    var foveationDecode: String = "—"

    /// Measured average raymarch steps taken to converge, per converged (hit)
    /// pixel — the headline cost metric the Performance dashboard tunes against
    /// (config "Ray Steps" is only the *budget*; this is what actually happened).
    /// Read back from a GPU atomic counter at ~2 Hz while step profiling is on.
    /// 0 = not currently measuring (UI shows "—").
    var avgStepsPerPixel: Double = 0

    /// User toggle for live step profiling. Mirrored to
    /// `BenchmarkManager.shared.liveStepMeasurement`, which arms the in-kernel
    /// counter. Off by default because the per-ray atomics add GPU cost.
    var stepProfilingEnabled: Bool = false
}

/// High-frequency hand tracking UI state isolated from AppModel so that
/// ~15 Hz updates (gestureStatus, leftHandTracked, rightHandTracked) only
/// invalidate HandTrackingStatusView, not every AppModel observer.
@MainActor
@Observable
final class HandTrackingState {
    var gestureStatus: String = "Waiting for immersive space…"
    var leftHandTracked: Bool = false
    var rightHandTracked: Bool = false
}

enum ExternalFileImportPayload {
    case preset(FractalPreset)
    case animation(AnimationScene)
}

struct ExternalFileImportRequest: Identifiable {
    let id = UUID()
    let fileName: String
    let fileExtension: String
    let payload: ExternalFileImportPayload
}

enum SceneNavigationDirection: Equatable {
    case previous
    case next
}

struct SceneNavigationFeedback: Identifiable, Equatable {
    let id: UUID
    let direction: SceneNavigationDirection
    let sceneName: String
}

struct ManualSceneNavigationRequest: Equatable {
    let id: UUID
    let direction: SceneNavigationDirection
}

struct ManualStaticSceneNavigationCursor: Equatable {
    let requestID: UUID
    let sceneID: UUID
}
