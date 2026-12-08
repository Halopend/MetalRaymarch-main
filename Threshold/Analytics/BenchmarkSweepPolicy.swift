import Foundation

/// Temporary measurement settings. Applying/restoring never persists a user's
/// benchmark overrides, and scene loading may safely reapply this same policy.
struct BenchmarkSweepPolicy {
    let tileSize: Int
    let resolutionScale: Float
    let renderQuality: Float
    let visionUpscaleScale: Float
    let adaptiveRenderQualityEnabled: Bool

    init(settings: RenderSettings) {
        let quality = settings.qualityConfig
        tileSize = quality.tileSize
        resolutionScale = quality.resolutionScale
        renderQuality = quality.renderQuality
        visionUpscaleScale = quality.visionUpscaleScale
        adaptiveRenderQualityEnabled = quality.adaptiveRenderQualityEnabled
    }

    func apply(to settings: RenderSettings) {
        settings.withPersistenceSuppressed {
            settings.tileSize = 0
            // The headset sweep measures the direct path. A viewport sweep
            // (iPhone, iPad, Mac) measures the frame as the user has it set up:
            // its render scale and upscaler are the configuration under test,
            // and each record carries the path and the rendered size.
            #if os(visionOS)
            settings.resolutionScale = 1
            #endif
            settings.renderQuality = renderQuality
            // A sweep measures the direct path at a fixed quality. The flag
            // is what holds that against THRESHOLD_VISION_UPSCALE, which
            // replaces the stored scale and would otherwise file upscaled
            // frames as direct-path results.
            settings.visionUpscaleScale = QualityConfig.visionUpscaleScaleOff
            settings.visionUpscaleForcedOff = true
            settings.adaptiveRenderQualityEnabled = false
        }
    }

    func restore(to settings: RenderSettings) {
        settings.withPersistenceSuppressed {
            settings.tileSize = tileSize
            settings.resolutionScale = resolutionScale
            settings.renderQuality = renderQuality
            settings.visionUpscaleScale = visionUpscaleScale
            settings.visionUpscaleForcedOff = false
            settings.adaptiveRenderQualityEnabled = adaptiveRenderQualityEnabled
        }
    }
}
