import Observation
import Foundation
import Metal
#if canImport(MetalFX)
import MetalFX
#endif
import simd

/// CPU mirror of the shader's `ReducedSecondaryIterations` (Shaders.metal):
/// the DESIGNED secondary (normal/shadow) fold count. Pipeline bake sites
/// previously passed `iterations - 2` as FC_SHADOW_ITERATIONS, so the
/// always-set function constant defeated the reduced-iteration design —
/// shadows/AO marched ~2.5× the designed cost on every specialized pipeline
/// (M10). Baking the shader-equivalent value keeps loop unrolling AND matches
/// the non-specialized runtime behavior exactly: `lodIterations` in the shader
/// is just `max(uniforms.fractalIterations, 2)` — the same base count the bake
/// is built from — and the cache key needs no new segment because the shadow
/// count is a pure function of the (fractal type, iteration count) already in
/// the key.
/// Lives here (not on `Renderer`) because preset prewarm derives the same
/// constant and this file is shared by every rendering backend + Quick Look.
func reducedSecondaryIterationsForShader(iterations: Int, fractalType: FractalModelType, forShadow: Bool) -> Int32 {
    switch fractalType {
    case .mandelbulb:
        return Int32(max(forShadow ? (iterations + 2) / 3 : (iterations + 1) / 3, 2))
    default:
        return Int32(max((iterations * 2) / 5, 3))
    }
}

/// Cross-platform CPU precomputation of frame-uniform shader values.
///
/// These pure functions are shared by every rendering backend — the visionOS
/// `Renderer` and the macOS/iOS `ViewportRenderer`. The
/// `Precomputed*` result types come from the shared `ShaderTypes.h` bridging
/// header, so this file compiles unchanged on all targets and is the single
/// source of truth for the math. Computing these once per frame on the CPU
/// eliminates expensive per-pixel work on the GPU (e.g. `powr()`, divisions and
/// `CameraPath` trig).
enum RenderPrecompute {

    /// Perspective projection matrix (right-handed, reverse-Z to `[0, 1]`).
    static func makePerspectiveProjection(fovyRadians: Float, aspect: Float, nearZ: Float, farZ: Float) -> matrix_float4x4 {
        let yScale = 1.0 / tan(fovyRadians * 0.5)
        let xScale = yScale / aspect
        let zScale = farZ / (nearZ - farZ)
        let wzScale = nearZ * farZ / (nearZ - farZ)

        return matrix_float4x4(columns: (
            SIMD4<Float>(xScale, 0, 0, 0),
            SIMD4<Float>(0, yScale, 0, 0),
            SIMD4<Float>(0, 0, zScale, -1),
            SIMD4<Float>(0, 0, wzScale, 0)
        ))
    }

    /// Shift the projected image by the offset reported to MetalFX, in input
    /// pixels measured right and down. With clip.w = -view.z, column 2 moves
    /// NDC in the opposite direction. The viewport also flips the Y axis.
    static func temporalProjection(_ projection: matrix_float4x4,
                                   jitterPixels: SIMD2<Float>,
                                   inputWidth: Int, inputHeight: Int) -> matrix_float4x4 {
        guard jitterPixels != .zero, inputWidth > 0, inputHeight > 0 else { return projection }
        var result = projection
        result.columns.2.x -= 2 * jitterPixels.x / Float(inputWidth)
        result.columns.2.y += 2 * jitterPixels.y / Float(inputHeight)
        return result
    }

    /// Largest cone-marching footprint tolerance, in pixels, at `strength == 1`.
    /// The baseline march threshold (`fma(t, 0.0008, …)` in `Shaders.metal`) is
    /// already a ~1-pixel cone, so the strength slider has to push the footprint
    /// past a single pixel to reduce step counts. The cost is that each ray stops
    /// this many pixels short of the true surface, so the rendered isosurface
    /// inflates by ~`strength·coneMarchMaxPixels` pixels everywhere ("fattening").
    /// Kept modest so even full strength stays a gentle puff, not a balloon.
    static let coneMarchMaxPixels: Float = 6.0

    /// Cone-marching hit-threshold growth per unit ray distance.
    ///
    /// Returns the world-space radius of one ray's projected footprint at depth 1,
    /// widened to `strength · coneMarchMaxPixels` pixels (after Mansour's
    /// *ConeMarchingPen* stop test). In the march the acceptance threshold becomes
    /// `max(baseEpsilon, coneMarchScale · t)`, so distant geometry — where a pixel
    /// already spans many surface units — stops well short while near geometry
    /// keeps the full fixed-epsilon sharpness. Returns 0 (a no-op) at `strength == 0`
    /// or for degenerate inputs.
    ///
    /// `projection.columns.1.y` is `cot(fovY/2)` (the `yScale` of every perspective
    /// matrix this app builds, and of `computeProjection` on visionOS — its
    /// asymmetry shifts only the frustum center, not this per-pixel size), so one
    /// pixel's angular size is `2·tan(fovY/2) / viewportHeight`.
    static func coneMarchScale(strength: Float,
                               sceneEnabled: Bool,
                               projection: matrix_float4x4,
                               viewportHeight: Float) -> Float {
        guard sceneEnabled, ConeMarchingSwitch.isEnabled else { return 0 }
        let s = strength.clamped(to: 0.0...QualityConfig.maximumConeMarchStrength)
        guard s > 0, viewportHeight > 1 else { return 0 }
        let cotHalfFovY = abs(projection.columns.1.y)   // = 1 / tan(fovY/2)
        guard cotHalfFovY > 1e-5 else { return 0 }
        let tanHalfFovY = 1.0 / cotHalfFovY
        let pixelFootprintPerDist = 2.0 * tanHalfFovY / viewportHeight
        return pixelFootprintPerDist * s * coneMarchMaxPixels
    }

    /// Raw per-pixel lateral footprint at depth 1: `2·tan(fovY/2) / viewportHeight`.
    ///
    /// This is `coneMarchScale` WITHOUT the LOD-widening `s · coneMarchMaxPixels`
    /// factor — the bare angular size of a single pixel, independent of the cone
    /// marching strength slider. The conservative cone coarse-prepass uses it to
    /// bound an 8×8 block's footprint at every march `t` (an exact lower bound on
    /// the nearest-surface entry distance). Returns 0 for degenerate inputs.
    ///
    /// `projection.columns.1.y` is `cot(fovY/2)` (the `yScale` of every perspective
    /// matrix this app builds), so one pixel's angular size is
    /// `2·tan(fovY/2) / viewportHeight`.
    static func pixelFootprintPerDist(projection: matrix_float4x4,
                                      viewportHeight: Float) -> Float {
        guard viewportHeight > 1 else { return 0 }
        let cotHalfFovY = abs(projection.columns.1.y)   // = 1 / tan(fovY/2)
        guard cotHalfFovY > 1e-5 else { return 0 }
        let tanHalfFovY = 1.0 / cotHalfFovY
        return 2.0 * tanHalfFovY / viewportHeight
    }

    /// Precompute fractal parameters (eliminates per-pixel `powr()` and division).
    static func makePrecomputedFractal(from settings: RenderSettingsSnapshot) -> PrecomputedFractalParams {
        let invMinRad = 1.0 / settings.minDistance
        var scale = SIMD4<Float>(repeating: settings.fractalScale * invMinRad)
        scale.w = abs(scale.w)

        let absScalem1 = abs(settings.fractalScale - 1.0)
        // Normalize the Mandelbox DE using the same iteration count as the fold loop.
        let absScalePow = pow(max(abs(settings.fractalScale), 1e-6),
                              Float(1 - settings.fractalIterations))
        let sphereRadiusSq = settings.sphereRadius * settings.sphereRadius

        // Formula-declared march profile (march-side tuning data — the shaders
        // contain no fractal-type logic). See FractalModelType.deMarchProfile.
        let profile = settings.fractalType == .custom
            ? (settings.formulaDefinition?.shaderContract?.marchProfile ?? DEMarchProfile(omegaCap: 1.2, hitThresholdScale: 1.0, startDistance: 0.05))
            : settings.fractalType.deMarchProfile
        return PrecomputedFractalParams(
            scale: scale,
            absScalem1: absScalem1,
            absScalePow: absScalePow,
            invSphereRadiusSq: 1.0 / sphereRadiusSq,
            sphereRadiusSq: sphereRadiusSq,
            foldingLimit: settings.foldingLimit,
            deOmegaCap: profile.omegaCap,
            deHitThresholdScale: profile.hitThresholdScale,
            deStartDistance: profile.startDistance
        )
    }

    /// Sun direction endpoints for the vibrance/softness lighting blend.
    /// `sunDirSoft` is the original un-normalized direction (length ~0.44), which
    /// naturally softens shadows, diffuse, and specular; `sunDirSharp` is its
    /// normalized counterpart for crisper shadows and stronger specular. The
    /// blend between them is precomputed here (frame-uniform) and passed to the
    /// GPU, so the shaders no longer need their own copies.
    static let sunDirSoft = SIMD3<Float>(0.3235, 0.0924, 0.2773)
    static let sunDirSharp = SIMD3<Float>(0.7420, 0.2119, 0.6360)

    /// The camera's axes in model space, without the model's scale: turns a
    /// camera-frame direction into a model-frame one.
    static func cameraRotation(inverseModelView m: simd_float4x4) -> simd_float3x3 {
        func axis(_ c: SIMD4<Float>, _ fallback: SIMD3<Float>) -> SIMD3<Float> {
            let v = SIMD3<Float>(c.x, c.y, c.z), length = simd_length(v)
            return length > 1e-12 && length.isFinite ? v / length : fallback
        }
        return simd_float3x3(axis(m.columns.0, SIMD3(1, 0, 0)), axis(m.columns.1, SIMD3(0, 1, 0)), axis(m.columns.2, SIMD3(0, 0, 1)))
    }

    /// Precompute lighting parameters (eliminates per-pixel `CameraPath` trig
    /// and the per-pixel vibrance/softness sun blend, which are frame-uniform).
    static func makePrecomputedLighting(time: Float,
                                        lightingMode: LightingMode,
                                        audioLevel: Float,
                                        bassLevel: Float = 0,
                                        midLevel: Float = 0,
                                        trebleLevel: Float = 0,
                                        beatIntensity: Float = 0,
                                        vibrance: Float = 0,
                                        lightingSoftness: Float = 0,
                                        spotlightBrightness: Float = 1,
                                        lightMotionSpeed: Float = 1,
                                        simpleAmbientFill: Float = 0.16,
                                        lights: SceneLights = SceneLights(),
                                        cameraToModel: simd_float3x3? = nil) -> PrecomputedLighting {
        let gTime = time * lightMotionSpeed * 0.01 + 15.00

        var spotLightPosition: SIMD3<Float>
        let lightIntensity: Float

        switch lightingMode {
        case .staticLight, .simple:
            // Unmoved, it is exactly where it always was; moved, it keeps that distance.
            let home = SIMD3<Float>(2.0, 1.5, 2.0)
            spotLightPosition = lights.spotAzimuth == SceneLights.defaultSpotAzimuth
                && lights.spotElevation == SceneLights.defaultSpotElevation
                ? home
                : SceneLights.direction(azimuth: lights.spotAzimuth, elevation: lights.spotElevation) * simd_length(home)
            lightIntensity = 1.0
        case .audioReactive:
            // Enhanced: use per-band data for richer light animation
            let basePos = SIMD3<Float>(1.5, 1.0, 1.5)
            let bassAmplitude = max(audioLevel, bassLevel) * 2.0
            let trebleSpeed = 2.0 + trebleLevel * 4.0  // Treble drives orbit speed
            let audioOffset = SIMD3<Float>(
                sin(gTime * trebleSpeed) * bassAmplitude,
                midLevel * 2.0,  // Mids drive vertical
                cos(gTime * trebleSpeed) * bassAmplitude
            )
            spotLightPosition = basePos + audioOffset
            lightIntensity = 0.5 + audioLevel * 1.0 + bassLevel * 0.5
        case .visualizer:
            // Dramatic: position jumps on beats, wide orbits, intensity pulses with bass
            let beatJump = beatIntensity * 3.0
            let orbitSpeed = 1.5 + midLevel * 3.0
            let basePos = SIMD3<Float>(
                sin(gTime * orbitSpeed) * (2.0 + bassLevel * 2.0) + beatJump * sin(gTime * 8.0),
                1.0 + trebleLevel * 2.0 + beatIntensity * 1.5,
                cos(gTime * orbitSpeed) * (2.0 + bassLevel * 2.0) + beatJump * cos(gTime * 8.0)
            )
            spotLightPosition = basePos
            lightIntensity = 0.3 + bassLevel * 1.5 + beatIntensity * 0.5
        case .animated:
            let pathT = gTime + 0.03
            let path = SIMD3<Float>(
                -0.78 + 3.0 * sin(2.14 * pathT),
                0.05 + 2.5 * sin(0.942 * pathT + 1.3),
                0.05 + 3.5 * cos(3.594 * pathT)
            )
            let offset = SIMD3<Float>(
                sin(gTime * 18.4),
                cos(gTime * 17.98),
                sin(gTime * 22.53)
            ) * 0.2
            spotLightPosition = path + offset
            lightIntensity = 0.9 + sin(gTime * 1.5) * 0.15
        }

        // === Vibrance/softness blend (hoisted from per-pixel
        // computeBlendedLighting in Shaders.metal) ===
        // Current system: vibrance drives sun direction + intensity; classic
        // system: fixed direction/diffuse. lightingSoftness blends between.
        let clampedSoftness = ControlCatalog.lightingSoftness.clamp(lightingSoftness)
        let sunDirNew = Self.sunDirSoft + (Self.sunDirSharp - Self.sunDirSoft) * vibrance
        let intensityScaleNew: Float = 0.7 + (1.2 - 0.7) * vibrance
        let sunDir = sunDirNew + (Self.sunDirSoft - sunDirNew) * clampedSoftness
        let sunDiffuseScale: Float = 0.15 + (0.2 - 0.15) * clampedSoftness
        let intensityScale = intensityScaleNew + (1.0 - intensityScaleNew) * clampedSoftness
        let specPower: Float = 20.0 + (110.0 - 20.0) * (1.0 - clampedSoftness)

        // Scene Lights: the sun keeps the length the blend gave it (standard
        // shading softens with it) and takes its direction from the sliders.
        var sunDirection = sunDir
        if lights.sunAzimuth != SceneLights.defaultSunAzimuth || lights.sunElevation != SceneLights.defaultSunElevation {
            sunDirection = SceneLights.direction(azimuth: lights.sunAzimuth, elevation: lights.sunElevation) * simd_length(sunDir)
        }
        // A light that follows the camera is set in the camera's frame
        // (azimuth 0 behind the viewer) and turned into the model's.
        if let cameraToModel {
            if lights.spotFollowsCamera { spotLightPosition = cameraToModel * spotLightPosition }
            if lights.sunFollowsCamera { sunDirection = cameraToModel * sunDirection }
        }

        return PrecomputedLighting(
            spotLightPosition: spotLightPosition,
            lightIntensity: lightIntensity * intensityScale * spotlightBrightness,
            spotSize: lights.spotSize,
            spotWarmth: lights.spotWarmth,
            sunStrength: lights.sunStrength,
            sunDir: sunDirection,
            sunDiffuseScale: sunDiffuseScale * lights.sunStrength,
            specPower: specPower,
            surfaceLighting: SIMD2<Float>(lightingMode == .simple ? 1 : 0, simpleAmbientFill)
        )
    }

    /// Precompute audio aggregates (avoids repeated max/weighted sums on GPU).
    static func makePrecomputedAudio(from settings: RenderSettingsSnapshot) -> PrecomputedAudio {
        let bass = settings.bassLevel
        let mid = settings.midLevel
        let treble = settings.trebleLevel
        let beat = settings.beatIntensity
        let maxBand = max(bass, max(mid, treble))
        let weighted = bass * 0.6 + mid * 0.3 + treble * 0.1

        return PrecomputedAudio(
            bands: SIMD4<Float>(bass, mid, treble, beat),
            energy: SIMD2<Float>(maxBand, weighted),
            pad: .zero
        )
    }

    /// Precompute fog helpers (inverse intensity avoids divides on GPU).
    static func makePrecomputedFog(from settings: RenderSettingsSnapshot) -> PrecomputedFog {
        let fogIntensity = settings.fogEnabled ? settings.fogIntensity : 0.0
        let invFog = fogIntensity > 1e-6 ? 1.0 / fogIntensity : 0.0
        return PrecomputedFog(
            fog: SIMD4<Float>(fogIntensity, invFog, settings.fogStart, settings.fogRate),
            color: SIMD4<Float>(settings.fogColor.x, settings.fogColor.y, settings.fogColor.z, 0.0)
        )
    }

    /// Zoom fog compensation defaults on for new scenes. Fog operates on
    /// MODEL-space march distance, so on zoom-out the fog sphere's world radius
    /// shrinks with the model and washes out the fractal. Scaling intensity by
    /// `effectiveScale` holds the fog's WORLD radius constant at its scale==1
    /// value across the whole zoom-out range — a no-op at scale >= 1, when the
    /// toggle is off, or when fog intensity is ~0. Previously hand-copied verbatim
    /// into all three render paths (Mac fragment, visionOS compute, Quick Look).
    static func applyZoomFogCompensation(_ fog: PrecomputedFog,
                                         enabled: Bool,
                                         effectiveScale: Float) -> PrecomputedFog {
        guard enabled else { return fog }
        let baseFog = fog.fog.x
        guard baseFog > 1e-6 else { return fog }
        let fogScale = min(1.0, max(effectiveScale, 1e-4))
        let fogIntensity = baseFog * fogScale
        let invFog = fogIntensity > 1e-6 ? 1.0 / fogIntensity : 0.0
        return PrecomputedFog(
            fog: SIMD4<Float>(fogIntensity, invFog, fog.fog.z, fog.fog.w),
            color: fog.color
        )
    }
}


/// Global Cone Marching on/off. Overrides every scene's authored strength:
/// while off the renderer marches as if strength were 0. A scene can also
/// opt out on its own (`SceneQualityValues.coneMarchingEnabled`); either
/// one being off disables it. Persisted and
/// observable (Acceleration card + Shortcut tab); the render thread reads
/// the plain `isEnabled` mirror.
@Observable
final class ConeMarchingSwitch {
    static let defaultsKey = "coneMarchingGloballyEnabled"
    @MainActor static let shared = ConeMarchingSwitch()

    /// Render-thread mirror; written only from the main thread.
    nonisolated(unsafe) static var isEnabled: Bool =
        UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true

    var enabled: Bool = ConeMarchingSwitch.isEnabled {
        didSet {
            Self.isEnabled = enabled
            UserDefaults.standard.set(enabled, forKey: Self.defaultsKey)
        }
    }
}


/// Zoom Compensation for fog on Vision Pro, one choice for every scene. Most
/// older scenes save theirs as off, from before the headset had a control for
/// it, so reading the scene's own would wash them out in fog. On unless turned
/// off. The render thread reads the plain `isEnabled` mirror.
@Observable
final class HeadsetZoomFogSwitch {
    static let defaultsKey = "headsetZoomFogCompensation"
    @MainActor static let shared = HeadsetZoomFogSwitch()

    /// Render-thread mirror; written only from the main thread.
    nonisolated(unsafe) static var isEnabled: Bool =
        UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true

    var enabled: Bool = HeadsetZoomFogSwitch.isEnabled {
        didSet {
            Self.isEnabled = enabled
            UserDefaults.standard.set(enabled, forKey: Self.defaultsKey)
        }
    }
}


/// Raymarch Heatmap diagnostic view: the renderer draws how many distance
/// evaluations each pixel's primary ray made instead of the shaded image.
/// Not saved, so a launch never opens on the heatmap. The render thread
/// reads the plain `isEnabled` mirror.
@Observable
final class MarchHeatmapSwitch {
    @MainActor static let shared = MarchHeatmapSwitch()

    /// Render-thread mirror; written only from the main thread. A benchmark
    /// run can start with it on (THRESHOLD_BENCHMARK_MARCH_HEATMAP=1) so the
    /// harness can capture heatmap PNGs.
    nonisolated(unsafe) static var isEnabled: Bool =
        ProcessInfo.processInfo.environment["THRESHOLD_BENCHMARK"] == "1"
            && ProcessInfo.processInfo.environment["THRESHOLD_BENCHMARK_MARCH_HEATMAP"] == "1"

    var enabled: Bool = MarchHeatmapSwitch.isEnabled {
        didSet { Self.isEnabled = enabled }
    }
}


/// The frame rate over the scene on Vision Pro. Saved under the key the Mac's viewport indicator uses. The render
/// thread reads the plain `isEnabled` mirror.
@Observable
final class FrameRateReadoutSwitch {
    @MainActor static let shared = FrameRateReadoutSwitch()
    static let defaultsKey = "ContentView.showFPSInHUD"

    /// Render-thread mirror; written only from the main thread.
    nonisolated(unsafe) private(set) static var isEnabled = UserDefaults.standard.bool(forKey: defaultsKey)

    var enabled: Bool = FrameRateReadoutSwitch.isEnabled {
        didSet {
            Self.isEnabled = enabled
            UserDefaults.standard.set(enabled, forKey: Self.defaultsKey)
        }
    }
}


/// Foveation View diagnostic on Vision Pro: colours the picture by how far
/// apart neighbouring rays are, after the compositor's rate map and Upscaling.
/// Not saved. The render thread reads the plain `isEnabled` mirror.
@Observable
final class FoveationViewSwitch {
    @MainActor static let shared = FoveationViewSwitch()

    /// Render-thread mirror; written only from the main thread.
    nonisolated(unsafe) static var isEnabled = false

    var enabled: Bool = FoveationViewSwitch.isEnabled {
        didSet { Self.isEnabled = enabled }
    }
}


/// Show Polytope, the guide lines of the primitive repeat being edited. Never
/// saved, and drawn only while the repeat's panel is on screen, so a scene is
/// not left with an outline nobody can switch off. The render thread reads the
/// plain `isEnabled` mirror.
@Observable
final class PrimitiveRepeatOutlineSwitch {
    @MainActor static let shared = PrimitiveRepeatOutlineSwitch()

    /// Render-thread mirror; written only from the main thread.
    nonisolated(unsafe) private(set) static var isEnabled = false

    var wanted = false { didSet { Self.isEnabled = wanted && isPanelVisible } }
    var isPanelVisible = false { didSet { Self.isEnabled = wanted && isPanelVisible } }
}


/// Mac/iOS anti-aliasing: one choice of method, which also picks the
/// scaler for Render Scales below 100%. Off and Edge AA upscale each
/// frame on its own (MetalFX Spatial); Edge AA first smooths the
/// rendered image's stair steps (edgeAntialias), at 100% too. Temporal
/// rebuilds edges from jittered earlier frames (MetalFX Temporal) below 100%
/// and smooths edges like Edge AA at 100%, where temporal cost more
/// than a full-resolution frame and did not look better. Persisted and
/// observable; the viewport renderer reads the static mirrors.
@Observable
final class MetalFXModeSetting {
    /// The scaler the renderer runs (and the benchmark harness names).
    enum Mode: String, CaseIterable, Identifiable, Sendable {
        case temporal, spatial, off
        var id: String { rawValue }
        var title: String {
            switch self {
            case .temporal: String(localized: "Temporal")
            case .spatial: String(localized: "Spatial")
            case .off: String(localized: "Off")
            }
        }
    }

    /// The method the person picks.
    enum Method: String, CaseIterable, Identifiable, Sendable {
        case off, edge, temporal
        var id: String { rawValue }
        var title: String {
            switch self {
            case .off: String(localized: "Off")
            case .edge: String(localized: "Edge AA")
            case .temporal: String(localized: "Temporal")
            }
        }
        var help: String {
            switch self {
            case .off: String(localized: "No anti-aliasing: edges show their stair steps. Cheapest.")
            case .edge: String(localized: "Smooths stair-stepped edges of each frame on its own. About 0.1 ms; never smears. Thin lines can still break up.")
            case .temporal: String(localized: "Builds smoother, truer edges from earlier frames, the best look below 100% Render Scale. Fast shape changes can soften fine detail for a moment. Scenes with a Convolution effect use Edge AA instead.")
            }
        }
        /// The iOS Simulator has no MetalFX, so no Temporal.
        static var available: [Method] {
            #if os(iOS) && !canImport(MetalFX)
            [.off, .edge]
            #else
            [.off, .edge, .temporal]
            #endif
        }
        /// Temporal at 50% had the lowest error for its GPU time on the
        /// owner's M1 Pro (Dec 2026 comparison against a 4x supersampled frame).
        /// iPhone and iPad start at full resolution, where there is nothing to
        /// upscale and Edge AA is what runs.
        static var defaultMethod: Method {
            #if os(iOS)
            .edge
            #else
            .temporal
            #endif
        }
    }

    static let defaultsKey = "antialiasingMethod"
    @MainActor static let shared = MetalFXModeSetting()

    /// Render-thread mirror; written only from the main thread.
    nonisolated(unsafe) static var renderMethod: Method = {
        let stored = UserDefaults.standard.string(forKey: defaultsKey).flatMap(Method.init(rawValue:))
        guard let stored, Method.available.contains(stored) else { return Method.defaultMethod }
        return stored
    }()

    /// MetalFX Temporal enlarges at most three times per side. A smaller
    /// Render Scale (iPhone and iPad go down to 10%) takes the single-frame
    /// upscale. The slack lets the 33% step count as a third.
    static func temporalFits(scale: Float) -> Bool { scale * 3 >= 0.985 }

    /// The smallest Render Scale Temporal runs at, as the slider shows it.
    static var temporalMinimumPercent: Int {
        QualityConfig.displayedResolutionPercent(0.33)
    }

    /// The scaler for Render Scales below 100%.
    static var renderMode: Mode { renderMethod == .temporal ? .temporal : .spatial }

    /// Whether single-frame paths smooth the rendered image's edges.
    static var antialiasesUpscale: Bool { renderMethod != .off }

    var method: Method = MetalFXModeSetting.renderMethod {
        didSet {
            Self.renderMethod = method
            UserDefaults.standard.set(method.rawValue, forKey: Self.defaultsKey)
        }
    }

    static let frameInterpolationKey = "frameInterpolationEnabled"

    /// The iOS Simulator has no MetalFX.
    static let frameInterpolationAvailable: Bool = {
        #if (os(macOS) || os(iOS)) && canImport(MetalFX)
        true
        #else
        false
        #endif
    }()
    static let frameInterpolationHelp = String(localized: "Shows a generated frame between rendered frames for smoother motion. Delays the picture by a frame or more, uses more memory and battery, and pauses itself where it would not show more frames. Shapes that change between frames are cross-faded.")

    /// Render-thread mirror; written only from the main thread.
    nonisolated(unsafe) static var renderFrameInterpolation = frameInterpolationStartsOn(
        stored: UserDefaults.standard.object(forKey: frameInterpolationKey) as? Bool,
        environment: ProcessInfo.processInfo.environment)

    /// On unless the person chose otherwise (Yean's choice, Dec 2026): an
    /// install that never touched the switch gets it too. Tests and
    /// benchmark runs measure the renderer without it unless they ask.
    static func frameInterpolationStartsOn(stored: Bool?, environment: [String: String]) -> Bool {
        if let stored { return stored }
        return environment["XCTestConfigurationFilePath"] == nil && environment["THRESHOLD_BENCHMARK"] == nil
    }

    /// Show a generated frame between each rendered pair (see
    /// `ViewportFrameInterpolator`). On by default; it trades a frame or more
    /// of delay for smoother motion.
    var frameInterpolation: Bool = MetalFXModeSetting.renderFrameInterpolation {
        didSet {
            Self.renderFrameInterpolation = frameInterpolation
            UserDefaults.standard.set(frameInterpolation, forKey: Self.frameInterpolationKey)
        }
    }
}
