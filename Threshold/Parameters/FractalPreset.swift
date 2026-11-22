//
//  FractalPreset.swift
//  Threshold
//
//  Represents a saved preset with all render settings and a preview image.
//  Extracted from PresetManager.swift for single-responsibility.
//

import SwiftUI
import Foundation
import ImageIO
import simd
import CryptoKit
import Compression

#if os(visionOS) || os(iOS)
typealias PlatformImage = UIImage
#elseif os(macOS)
typealias PlatformImage = NSImage
#endif

// MARK: - Canonical scene state

/// Describes why a state snapshot is being restored. A shared scene is allowed
/// to opt into comfort features, but it must not turn off a user's safety bubble.
/// Session/preview restoration, on the other hand, must reproduce the captured
/// state exactly so cancel and relaunch are lossless.
enum SceneRestoreScope: Sendable {
    case scene
    case session
}

/// Scene-owned quality and containment. Device/hardware tuning (foveation,
/// temporal reprojection, adaptive resolution, etc.) is
/// intentionally absent: those settings belong to the destination device.
struct SceneQualityState: Codable, Equatable {
    // Scenes that do not author a DE budget open at the Low quality preset —
    // the same factory default as a fresh install (see QualityConfig).
    var baseFractalIterations: Int = QualityConfig.defaultFractalIterations
    var baseMaxRaySteps: Int = QualityConfig.defaultMaxRaySteps
    var resolutionScale: Float?
    var tileSize: Int?
    var coneMarchStrength: Float?
    var shadowsEnabled: Bool = true
    var boundingShapeEnabled: Bool = false
    var boundingShapeRadius: Float = 6.0
    var boundingShapeFogMode: Int = 0
    var boundingShapeShadowDepth: Float = 0.35
    var boundingShapeType: Float = 0.0
    var boundToSpaceEnabled: Bool = false
    var boundToSpaceMode: Int = 0
    var boundSpaceWidth: Float = 4.0
    var boundSpaceDepth: Float = 4.0
    var boundSpaceHeight: Float = 2.5
    var boundAmbientStrength: Float = 0.5
    var envScrunchEnabled: Bool = false
    var envScrunchMode: Int = 0
    var envScrunchStrength: Float = 0.8
    var envScrunchReach: Float = 0.75
    var envScrunchContain: Int = 0
    var envScrunchContainFeather: Float = 0.1
    var zoomFogCompensationEnabled: Bool = false

    init() {}

    init(_ config: QualityConfig) {
        baseFractalIterations = config.baseFractalIterations
        baseMaxRaySteps = config.baseMaxRaySteps
        resolutionScale = config.resolutionScale
        coneMarchStrength = config.coneMarchStrength
        tileSize = config.tileSize
        shadowsEnabled = config.shadowsEnabled
        boundingShapeEnabled = config.boundingSphereSkipEnabled
        boundingShapeRadius = config.boundingShapeRadius
        boundingShapeFogMode = config.boundingShapeFogMode
        boundingShapeShadowDepth = config.boundingShapeShadowDepth
        boundingShapeType = config.boundingShapeType
        boundToSpaceEnabled = config.boundToSpaceEnabled
        boundToSpaceMode = config.boundToSpaceMode
        boundSpaceWidth = config.boundSpaceWidth
        boundSpaceDepth = config.boundSpaceDepth
        boundSpaceHeight = config.boundSpaceHeight
        boundAmbientStrength = config.boundAmbientStrength
        envScrunchEnabled = config.envScrunchEnabled
        envScrunchMode = config.envScrunchMode
        envScrunchStrength = config.envScrunchStrength
        envScrunchReach = config.envScrunchReach
        envScrunchContain = config.envScrunchContain
        envScrunchContainFeather = config.envScrunchContainFeather
        zoomFogCompensationEnabled = config.zoomFogCompensationEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case baseFractalIterations, baseMaxRaySteps, resolutionScale, tileSize, coneMarchStrength
        case shadowsEnabled
        case boundingShapeEnabled, boundingShapeRadius, boundingShapeFogMode
        case boundingShapeShadowDepth, boundingShapeType
        case boundToSpaceEnabled, boundToSpaceMode, boundSpaceWidth, boundSpaceDepth, boundSpaceHeight
        case boundAmbientStrength
        case envScrunchEnabled, envScrunchMode, envScrunchStrength, envScrunchReach
        case envScrunchContain, envScrunchContainFeather
        case zoomFogCompensationEnabled
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        baseFractalIterations = try c.decodeIfPresent(Int.self, forKey: .baseFractalIterations) ?? QualityConfig.defaultFractalIterations
        baseMaxRaySteps = try c.decodeIfPresent(Int.self, forKey: .baseMaxRaySteps) ?? QualityConfig.defaultMaxRaySteps
        resolutionScale = try c.decodeIfPresent(Float.self, forKey: .resolutionScale)
        tileSize = try c.decodeIfPresent(Int.self, forKey: .tileSize)
        coneMarchStrength = try c.decodeIfPresent(Float.self, forKey: .coneMarchStrength)
        // Legacy scene JSON may still carry "coneMarchCompatible"/"recommendedQuality"
        // performance-profile keys; they are intentionally ignored (unknown keys
        // decode away) — scenes render through the same pipeline and user
        // settings as every other scene.
        shadowsEnabled = try c.decodeIfPresent(Bool.self, forKey: .shadowsEnabled) ?? true
        boundingShapeEnabled = try c.decodeIfPresent(Bool.self, forKey: .boundingShapeEnabled) ?? false
        boundingShapeRadius = try c.decodeIfPresent(Float.self, forKey: .boundingShapeRadius) ?? 6.0
        boundingShapeFogMode = try c.decodeIfPresent(Int.self, forKey: .boundingShapeFogMode) ?? 0
        boundingShapeShadowDepth = try c.decodeIfPresent(Float.self, forKey: .boundingShapeShadowDepth) ?? 0.35
        boundingShapeType = try c.decodeIfPresent(Float.self, forKey: .boundingShapeType) ?? 0.0
        boundToSpaceEnabled = try c.decodeIfPresent(Bool.self, forKey: .boundToSpaceEnabled) ?? false
        boundToSpaceMode = try c.decodeIfPresent(Int.self, forKey: .boundToSpaceMode) ?? 0
        boundSpaceWidth = try c.decodeIfPresent(Float.self, forKey: .boundSpaceWidth) ?? 4.0
        boundSpaceDepth = try c.decodeIfPresent(Float.self, forKey: .boundSpaceDepth) ?? 4.0
        boundSpaceHeight = try c.decodeIfPresent(Float.self, forKey: .boundSpaceHeight) ?? 2.5
        boundAmbientStrength = try c.decodeIfPresent(Float.self, forKey: .boundAmbientStrength) ?? 0.5
        envScrunchEnabled = try c.decodeIfPresent(Bool.self, forKey: .envScrunchEnabled) ?? false
        envScrunchMode = try c.decodeIfPresent(Int.self, forKey: .envScrunchMode) ?? 0
        envScrunchStrength = try c.decodeIfPresent(Float.self, forKey: .envScrunchStrength) ?? 0.8
        envScrunchReach = try c.decodeIfPresent(Float.self, forKey: .envScrunchReach) ?? 0.75
        envScrunchContain = try c.decodeIfPresent(Int.self, forKey: .envScrunchContain) ?? 0
        envScrunchContainFeather = try c.decodeIfPresent(Float.self, forKey: .envScrunchContainFeather) ?? 0.1
        zoomFogCompensationEnabled = try c.decodeIfPresent(Bool.self, forKey: .zoomFogCompensationEnabled) ?? false
    }
}

/// Scene-authored display state. `showMusicShortcuts` is deliberately not here;
/// it is application chrome, not part of a rendered scene.
struct SceneDisplayState: Codable, Equatable {
    var lightingPlay: Bool = false
    var spotlightBrightness: Float = 1
    var lightMotionSpeed: Float = 1
    var surfaceEffect: SurfaceEffectConfig?
    var simpleAmbientFill: Float = 0.16
    var lightingMode: LightingMode = .animated
    var sphericalInversionMode: SphericalInversionMode = .off
    var sphericalInversionRadius: Float = 2.0
    var sphereProjectionEnabled: Bool = false
    var sphereProjectionBlend: Float = 1.0
    var sphereProjectionRadius: Float = 1.0
    var deIterationMismatch: Float = ControlCatalog.deIterationMismatch.defaultValue
    var platformRadius: Float = ControlCatalog.platformRadius.defaultValue
    var platformEnabled: Bool = true

    init() {}

    init(_ config: DisplayConfig) {
        lightingPlay = config.lightingPlay
        spotlightBrightness = config.spotlightBrightness
        lightMotionSpeed = config.lightMotionSpeed
        surfaceEffect = config.surfaceEffect
        simpleAmbientFill = config.simpleAmbientFill
        lightingMode = config.lightingMode
        sphericalInversionMode = config.sphericalInversionMode
        sphericalInversionRadius = config.sphericalInversionRadius
        sphereProjectionEnabled = config.sphereProjectionEnabled
        sphereProjectionBlend = config.sphereProjectionBlend
        sphereProjectionRadius = config.sphereProjectionRadius
        deIterationMismatch = config.deIterationMismatch
        platformRadius = config.platformRadius
        platformEnabled = config.platformEnabled
    }

    var resolvedSurfaceEffect: SurfaceEffectConfig {
        surfaceEffect ?? (lightingMode == .simple ? .simple(ambient: simpleAmbientFill) : .standard)
    }

    private enum CodingKeys: String, CodingKey {
        case spotlightBrightness
        case lightMotionSpeed
        case surfaceEffect
        case simpleAmbientFill
        case lightingPlay, lightingMode, sphericalInversionMode, sphericalInversionRadius
        case sphereProjectionEnabled, sphereProjectionBlend, sphereProjectionRadius
        case deIterationMismatch, platformRadius, platformEnabled
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lightingPlay = try c.decodeIfPresent(Bool.self, forKey: .lightingPlay) ?? false
        spotlightBrightness = try c.decodeIfPresent(Float.self, forKey: .spotlightBrightness) ?? 1
        lightMotionSpeed = try c.decodeIfPresent(Float.self, forKey: .lightMotionSpeed) ?? 1
        surfaceEffect = try c.decodeIfPresent(SurfaceEffectConfig.self, forKey: .surfaceEffect)
        simpleAmbientFill = try c.decodeIfPresent(Float.self, forKey: .simpleAmbientFill) ?? 0.16
        lightingMode = try c.decodeIfPresent(LightingMode.self, forKey: .lightingMode) ?? .animated
        sphericalInversionMode = try c.decodeIfPresent(SphericalInversionMode.self, forKey: .sphericalInversionMode) ?? .off
        sphericalInversionRadius = try c.decodeIfPresent(Float.self, forKey: .sphericalInversionRadius) ?? 2.0
        sphereProjectionEnabled = try c.decodeIfPresent(Bool.self, forKey: .sphereProjectionEnabled) ?? false
        sphereProjectionBlend = try c.decodeIfPresent(Float.self, forKey: .sphereProjectionBlend) ?? 1.0
        sphereProjectionRadius = try c.decodeIfPresent(Float.self, forKey: .sphereProjectionRadius) ?? 1.0
        deIterationMismatch = try c.decodeIfPresent(Float.self, forKey: .deIterationMismatch)
            ?? ControlCatalog.deIterationMismatch.defaultValue
        platformRadius = try c.decodeIfPresent(Float.self, forKey: .platformRadius)
            ?? ControlCatalog.platformRadius.defaultValue
        platformEnabled = try c.decodeIfPresent(Bool.self, forKey: .platformEnabled) ?? true
    }
}

/// Both the legacy/custom single warp and the composable transform stack. The
/// former was previously live-only and therefore disappeared on save/reset.
struct SceneSpaceState: Codable, Equatable {
    var warpStrength: Float = 0.0
    var warpOrigin: SIMD3<Float> = .zero
    var warpAxis: SIMD3<Float> = SIMD3<Float>(0, 1, 0)
    var warpStack: [SpaceWarpOpValue] = []
}

struct SceneMotionState: Codable, Equatable {
    var infiniteZoomEnabled: Bool = false
    var infiniteZoomRate: Float = 0.15
}

/// Legacy presentation metadata retained for round-trip compatibility. Current
/// scene loads do not restore this value: Immersive/Window/Mixed is user-owned,
/// with `mixedModeScene` as the one explicit per-scene Mixed override.
struct ScenePresentationState: Codable, Equatable {
    var immersionStyle: String?
}

/// Versioned, domain-shaped source of truth for scene capture/restore. The old
/// flat FractalPreset fields remain encoded for older app builds and are applied
/// after this envelope as compatibility overrides.
struct SceneState: Codable, Equatable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int = currentSchemaVersion
    var geometry: GeometryConfig = GeometryConfig()
    var color: ColorConfig = ColorConfig()
    var lighting: LightingConfig = LightingConfig()
    var quality: SceneQualityState = SceneQualityState()
    var display: SceneDisplayState = SceneDisplayState()
    var safetyBubble: SafetyBubbleConfig = SafetyBubbleConfig()
    var handAttraction: HandAttractionConfig = HandAttractionConfig()
    var audioReactive: AudioReactiveConfig = AudioReactiveConfig()
    var space: SceneSpaceState = SceneSpaceState()
    var motion: SceneMotionState = SceneMotionState()
    var presentation: ScenePresentationState = ScenePresentationState()

    init() {}

    init(capturing settings: RenderSettings, immersionStyle: String? = nil) {
        self.init()
        settings.withSceneTransaction {
            geometry = settings.geometryConfig
            color = settings.colorConfig
            lighting = settings.lightingConfig
            quality = SceneQualityState(settings.qualityConfig)
            display = SceneDisplayState(settings.displayConfig)
            safetyBubble = settings.safetyBubbleConfig
            handAttraction = settings.handAttractionConfig
            audioReactive = settings.audioReactiveConfig
            space = SceneSpaceState(
                warpStrength: settings.spaceWarpStrength,
                warpOrigin: settings.spaceWarpOrigin,
                warpAxis: settings.spaceWarpAxis,
                warpStack: settings.spaceWarpStack
            )
            motion = SceneMotionState(
                infiniteZoomEnabled: settings.infiniteZoomEnabled,
                infiniteZoomRate: settings.infiniteZoomRate
            )
            presentation = ScenePresentationState(immersionStyle: immersionStyle)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, geometry, color, lighting, quality, display
        case safetyBubble, handAttraction, audioReactive, space, motion, presentation
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        geometry = (try? c.decodeIfPresent(GeometryConfig.self, forKey: .geometry)) ?? GeometryConfig()
        color = (try? c.decodeIfPresent(ColorConfig.self, forKey: .color)) ?? ColorConfig()
        lighting = (try? c.decodeIfPresent(LightingConfig.self, forKey: .lighting)) ?? LightingConfig()
        quality = (try? c.decodeIfPresent(SceneQualityState.self, forKey: .quality)) ?? SceneQualityState()
        display = (try? c.decodeIfPresent(SceneDisplayState.self, forKey: .display)) ?? SceneDisplayState()
        safetyBubble = (try? c.decodeIfPresent(SafetyBubbleConfig.self, forKey: .safetyBubble)) ?? SafetyBubbleConfig()
        handAttraction = (try? c.decodeIfPresent(HandAttractionConfig.self, forKey: .handAttraction)) ?? HandAttractionConfig()
        audioReactive = (try? c.decodeIfPresent(AudioReactiveConfig.self, forKey: .audioReactive)) ?? AudioReactiveConfig()
        space = (try? c.decodeIfPresent(SceneSpaceState.self, forKey: .space)) ?? SceneSpaceState()
        // Heal repeat groups split by an interloper op — scene files are external
        // input, and everything downstream (the Transformations editor above all)
        // assumes one groupID names one contiguous run.
        space.warpStack = space.warpStack.normalizingGroupContiguity()
        motion = (try? c.decodeIfPresent(SceneMotionState.self, forKey: .motion)) ?? SceneMotionState()
        presentation = (try? c.decodeIfPresent(ScenePresentationState.self, forKey: .presentation)) ?? ScenePresentationState()
    }

    /// Apply only scene-owned lanes, merging them over the destination device's
    /// acceleration preferences. Domain config setters are non-persisting, which
    /// also makes this safe for animation playback and external preview.
    func apply(to settings: RenderSettings,
               includePerformance: Bool,
               scope: SceneRestoreScope) {
        settings.withSceneReplacement {
            settings.geometryConfig = geometry
            settings.targetMinDistance = geometry.minDistance
            settings.targetFoldingLimit = geometry.foldingLimit
            settings.targetSphereRadius = geometry.sphereRadius
            settings.targetFractalScale = geometry.fractalScale
            settings.targetPosition = geometry.position
            settings.targetWorldRotation = geometry.worldRotation
            settings.targetDetailScale = geometry.detailScale

            let preservedResolutionScale = settings.resolutionScale
            var mergedQuality = settings.qualityConfig
            mergedQuality.baseFractalIterations = quality.baseFractalIterations
            mergedQuality.baseMaxRaySteps = scope == .scene
                ? QualityPreset.sceneRaySteps(quality.baseMaxRaySteps, current: mergedQuality.baseMaxRaySteps, fractalType: geometry.fractalType)
                : quality.baseMaxRaySteps
            if includePerformance {
                if let tileSize = quality.tileSize {
                    mergedQuality.tileSize = tileSize
                }
            }
            if let strength = quality.coneMarchStrength {
                mergedQuality.coneMarchStrength = ControlCatalog.coneMarchStrength.clamp(strength)
            }
            mergedQuality.shadowsEnabled = quality.shadowsEnabled
            mergedQuality.boundingSphereSkipEnabled = quality.boundingShapeEnabled
            mergedQuality.boundingShapeRadius = quality.boundingShapeRadius
            mergedQuality.boundingShapeFogMode = quality.boundingShapeFogMode
            mergedQuality.boundingShapeShadowDepth = quality.boundingShapeShadowDepth
            mergedQuality.boundingShapeType = quality.boundingShapeType
            // Bound to Space is scene-authored containment, just like the shape
            // bound. Preserve its enable bit as well as its dimensions.
            mergedQuality.boundToSpaceEnabled = quality.boundToSpaceEnabled
            mergedQuality.boundToSpaceMode = quality.boundToSpaceMode
            mergedQuality.boundSpaceWidth = quality.boundSpaceWidth
            mergedQuality.boundSpaceDepth = quality.boundSpaceDepth
            mergedQuality.boundSpaceHeight = quality.boundSpaceHeight
            mergedQuality.boundAmbientStrength = quality.boundAmbientStrength
            mergedQuality.envScrunchEnabled = quality.envScrunchEnabled
            mergedQuality.envScrunchMode = quality.envScrunchMode
            mergedQuality.envScrunchStrength = quality.envScrunchStrength
            mergedQuality.envScrunchReach = quality.envScrunchReach
            mergedQuality.envScrunchContain = quality.envScrunchContain
            mergedQuality.envScrunchContainFeather = quality.envScrunchContainFeather
            mergedQuality.zoomFogCompensationEnabled = quality.zoomFogCompensationEnabled
            settings.qualityConfig = mergedQuality
            settings.resolutionScale = preservedResolutionScale

            settings.colorConfig = color
            settings.lightingConfig = lighting

            var mergedDisplay = settings.displayConfig
            mergedDisplay.lightingPlay = display.lightingPlay
            mergedDisplay.spotlightBrightness = display.spotlightBrightness
            mergedDisplay.lightMotionSpeed = display.lightMotionSpeed
            mergedDisplay.surfaceEffect = display.surfaceEffect
            mergedDisplay.simpleAmbientFill = display.simpleAmbientFill
            mergedDisplay.lightingMode = display.lightingMode
            mergedDisplay.sphericalInversionMode = display.sphericalInversionMode
            mergedDisplay.sphericalInversionRadius = display.sphericalInversionRadius
            mergedDisplay.sphereProjectionEnabled = display.sphereProjectionEnabled
            mergedDisplay.sphereProjectionBlend = display.sphereProjectionBlend
            mergedDisplay.sphereProjectionRadius = display.sphereProjectionRadius
            mergedDisplay.deIterationMismatch = display.deIterationMismatch
            mergedDisplay.platformRadius = display.platformRadius
            mergedDisplay.platformEnabled = display.platformEnabled
            settings.displayConfig = mergedDisplay

            if scope == .session || safetyBubble.enabled {
                settings.safetyBubbleConfig = safetyBubble
            }
            settings.handAttractionConfig = handAttraction
            settings.audioReactiveConfig = audioReactive

            settings.spaceWarpStrength = space.warpStrength
            settings.spaceWarpOrigin = space.warpOrigin
            settings.spaceWarpAxis = space.warpAxis
            settings.spaceWarpStack = space.warpStack
            settings.infiniteZoomEnabled = motion.infiniteZoomEnabled
            settings.infiniteZoomRate = motion.infiniteZoomRate
        }
    }
}

/// Where a saved document is allowed to appear. Replaces the reserved
/// `"Screen only"` / `"Mac only"` tags, which older builds wrote into `tags`.
/// Those tags are still *read* (see the decode shim in `FractalPreset` /
/// `AnimationScene`) and still *written* alongside this field for one release,
/// so files stay readable by builds that predate it.
///
/// Defined here rather than in the app-only `SceneTags.swift` because the Quick
/// Look targets compile `FractalPreset` without the scene-tagging UI.
enum PlatformVisibility: String, Codable, CaseIterable, Sendable {
    /// Every platform.
    case all
    /// Flat displays — macOS, iPadOS, iOS. Hidden from visionOS.
    case flat
    /// macOS only. Hidden from visionOS and iPadOS/iOS.
    case mac

    /// Legacy reserved tag strings. The single source of truth for both the
    /// decode shim here and `SceneTagging`.
    static let flatLegacyTag = "Screen only"
    static let macLegacyTag = "Mac only"

    /// True for a tag that only encoded visibility; it must not be shown as a
    /// user tag once the field is authoritative.
    static func isReservedTag(_ tag: String) -> Bool {
        let lowered = tag.lowercased()
        return lowered == flatLegacyTag.lowercased() || lowered == macLegacyTag.lowercased()
    }

    /// Resolve visibility from a legacy reserved-tag list, if present.
    static func fromLegacyTags(_ tags: [String]) -> PlatformVisibility? {
        for tag in tags {
            let lowered = tag.lowercased()
            if lowered == macLegacyTag.lowercased() { return .mac }
            if lowered == flatLegacyTag.lowercased() { return .flat }
        }
        return nil
    }

    /// The reserved tag this value used to be written as, for one-release
    /// backward-compatible exports. `nil` for `.all`.
    var legacyTag: String? {
        switch self {
        case .all: return nil
        case .flat: return Self.flatLegacyTag
        case .mac: return Self.macLegacyTag
        }
    }

    /// Resolve an optional field, treating "absent" as unrestricted.
    static func resolved(_ value: PlatformVisibility?) -> PlatformVisibility { value ?? .all }

    /// Whether a document with this visibility appears on a host that does or
    /// does not include flat-only and Mac-only content.
    func isVisible(includesScreenOnly: Bool, includesMacOnly: Bool) -> Bool {
        switch self {
        case .all: return true
        case .flat: return includesScreenOnly
        case .mac: return includesMacOnly
        }
    }
}

/// Represents a saved preset with all render settings and a preview image
struct FractalPreset: Codable, Identifiable {
    static let currentSchemaVersion = 4

    let id: UUID
    var name: String
    /// User-authored labels used to build flexible collections in Explore.
    /// Empty for scenes written before tagging was introduced.
    var tags: [String] = [] /// Platform gate. Optional so files written before the field existed decode
    /// to `nil` (unrestricted) after the legacy-tag shim runs.
    var platformVisibility: PlatformVisibility?
    /// Folder category this file was last saved into, relative to its kind root
    /// (`["Caverns", "Ice Caves"]`). A portability hint for sharing; the on-disk
    /// folder always wins once the file lives in a store.
    var categoryPath: [String]?
    /// Explicit Jumping Off classification. Replaces the hardcoded
    /// `jumpingOffNameOverrides` name list: a scene belongs to Jumping Off when
    /// it has no music mappings, or when this flag is set (which is how a
    /// music-reactive scene opts back in). Optional so older files decode to
    /// `nil`, meaning "classify by content".
    var jumpingOff: Bool?
    var createdAt: Date
    /// Last time this preset's content was created or modified. Drives newest-wins
    /// conflict resolution in the iCloud merge. Decodes to `createdAt` for presets
    /// saved before this field existed (backward-compatible).
    var updatedAt: Date
    var thumbnailData: Data?  // PNG image data
    var rating: Int = 0 // 0-5 stars
    
    // Common settings
    var fractalIterations: Int = QualityConfig.defaultFractalIterations
    var maxRaySteps: Int = QualityConfig.defaultMaxRaySteps
    var colorMix: Float = 0.5
    var colorIterations: Float = 8.0
    var position: SIMD3<Float> = .zero
    var scale: Float = 1.0 // Scene-style settings
    var fractalType: FractalModelType = .mandelbox
    var colorScheme: ColorScheme = .classic
    var colorSchemeSaturation: Float = 1.7
    var colorSchemeContrast: Float = 1.08
    var colorSchemeGamma: Float = 0.85
    var colorSchemeVibrance: Float? = 0.8
    var colorSchemeCurve: Float? = 0.0
    var colorSchemeShadows: Float? = -0.018
    var colorSchemeHighlights: Float? = 0.02 // Mandelbox parameters
    var minDistance: Float = 0.8
    var fractalScale: Float = 2.8
    var foldingLimit: Float = 1.0
    var sphereRadius: Float = 0.5 // Formula parameters (non-Mandelbox fractal types)
    // Stored as raw float array [0..15] to avoid C-struct Codable issues.
    var formulaParamValues: [Float]?
    
    // Performance settings (optional to save)
    var resolutionScale: Float?
    var tileSize: Int?

    // NOTE: the per-scene performance profile (cone-march compatibility gate,
    // recommended-quality floor) was removed from the scene-load payload:
    // scenes must render through exactly the same pipeline and the same user
    // settings as every other scene — a scene-level override creates a silent
    // disparity between curated scenes and user-authored ones. Legacy scene
    // files carrying those keys decode them away harmlessly.
    
    // Orientation & detail zoom
    var worldRotationX: Float?
    var worldRotationY: Float?
    var worldRotationZ: Float?
    var worldRotationW: Float?
    var detailScale: Float?
    
    // Safety bubble
    var safetyBubbleEnabled: Bool?
    var safetyBubbleRadius: Float?
    var safetyBubbleShape: Float?
    var safetyBubbleBlend: Float?

    // Hand Attraction (visionOS): whole domain config saved as one blob —
    // its own Codable is tolerant, so new fields never break old scenes.
    var handAttraction: HandAttractionConfig?

    // === SPACE TRANSFORMS (Space module) ===
    // Domain/space-level transforms owned by DisplayConfig. These were previously
    // dropped on save/load (the fields existed only in DisplayConfig, never in the
    // preset), so a scene authored with sphere inversion/projection silently lost
    // them. Optional for backward compatibility — older files decode to nil and the
    // live settings keep their current values.
    var sphericalInversionMode: SphericalInversionMode?
    var sphericalInversionRadius: Float?
    var sphereProjectionEnabled: Bool?
    var sphereProjectionBlend: Float?
    var sphereProjectionRadius: Float?
    // Legacy DE iteration mismatch ("Accidental Sphere Projection" look); nil/0 = off.
    var deIterationMismatch: Float?
    // Composable domain-transform stack (Transformations section). Optional for
    // backward compatibility — older files decode to nil and keep live values.
    var spaceWarpOps: [SpaceWarpOpValue]?

    // === MODULAR LIGHTING EFFECTS (v2.0) ===
    // Card-based lighting system with presets
    var spotlightBrightness: Float?
    var lightMotionSpeed: Float?
    var surfaceEffect: SurfaceEffectConfig?
    var simpleAmbientFill: Float?
    var lightingMode: LightingMode?
    var lightingPreset: LightingPreset?
    var hueRotationEffect: HueRotationEffect?
    var pulseEffect: PulseEffect?
    var glowEffect: GlowEffect?
    var bloomEffect: BloomEffect?
    var edgeDetectionEffect: EdgeDetectionEffect?
    var convolutionEffect: ConvolutionEffect?
    var fogEffect: FogEffect?
    var gradientCycleEffect: GradientCycleEffect?
    var linearRailEffect: LinearRailEffect?
    
    // === COLOR SCHEME AUTO-TRANSITION ===
    var colorSchemeAutoTransition: Bool?
    var colorSchemeAutoInterval: Float?
    var colorSchemeTransitionDuration: Float?
    
    // === GRADIENT COLORING SYSTEM (v2.1) ===
    var gradientState: GradientState?
    var lightingSoftness: Float?
    /// Legacy field — mappings array only. Kept for backward compatibility with builds
    /// that cannot read `audioReactiveConfig`. New code always uses `audioReactiveConfig`.
    var musicReactiveMappings: [MusicReactiveMapping]?
    /// Full audio-reactive configuration: master toggle, amount, sensitivities,
    /// beat punch, triplet gains, and per-target mappings.
    var audioReactiveConfig: AudioReactiveConfig?

    /// Optional embedded distance estimator + parameter metadata.
    /// When present, the preset is self-contained: the renderer compiles the embedded
    /// Metal source at load time and renders via `FractalModelType.custom` instead of
    /// a built-in formula. Older app versions ignore this field.
    var embeddedFormula: EmbeddedFormula?

    // === MODULE LAYER (additive, backward-compatible) ===
    /// Scene schema version. Purely diagnostic — decoding never depends on it.
    var schemaVersion: Int?
    /// Typed/keyed params grouped by module (see `ModuleRegistry`). Coexists with
    /// the flat fields above: on load, flat fields apply first, then these module
    /// blocks apply with per-fractal capability filtering. Absent in older scenes.
    var modules: [String: ModuleParamBlock]?
    /// Canonical domain-shaped scene snapshot. Flat fields remain alongside it
    /// for older builds and externally-authored v1/v2 scenes.
    var sceneState: SceneState?
    /// Decode-only/apply routing for a valid schema-3 document that contains the
    /// canonical envelope but omits the legacy compatibility projection. Current
    /// writers normally dual-write; retaining this marker makes a decode/encode
    /// cycle keep canonical-only semantics instead of inventing default overrides.
    private var appliesLegacyFlatFields: Bool = true

    // === ADDITIONAL SCENE STATE (previously dropped on save) ===
    // Visual scene state that lives in the domain configs but was never captured
    // into the preset, so authoring it then saving silently lost it on reload
    // (same class of bug as the sphere transforms above). All optional for
    // backward compatibility — older files decode to nil and `apply` leaves the
    // live value untouched. Device-local performance/acceleration settings
    // (QualityConfig) are intentionally NOT included: a scene must not force
    // foveation/cone-march/etc. onto another device.
    var platformEnabled: Bool?            // DisplayConfig — glass-floor on/off
    var mixedModeScene: Bool?             // visionOS — explicit per-scene request for Mixed immersion (passthrough background)
    var boundingShapeEnabled: Bool?       // Bounding Shape (sphere) clip on/off
    var boundingShapeRadius: Float?       // Bounding Shape radius, model units
    var boundingShapeFogEnabled: Bool?    // legacy — migrated into boundingShapeFogMode on load
    var boundingShapeFogMode: Int?        // Bounding edge treatment: 0=off, 1=Ghost Fade, 2=Inner Shadow
    var boundingShapeShadowDepth: Float?  // Inner Shadow band width, fraction of boundingShapeRadius
    var boundingShapeType: Float?         // Bounding Shape family/preset (sphere/cube/platonic), same encoding as safetyBubbleShape
    var boundToSpaceEnabled: Bool?        // Bound to Space (assumed-room clip) on/off
    var boundToSpaceMode: Int?            // 0 = Match Space, 1 = Ceiling Open, 2 = Walls Open
    var boundSpaceWidth: Float?           // assumed room width (world x), meters
    var boundSpaceDepth: Float?           // assumed room depth (world z), meters
    var boundSpaceHeight: Float?          // assumed room height (world y), meters
    var boundAmbientStrength: Float?      // room-derived ambient occlusion, 0 = off
    // Environment Scrunch — scene-authored artistic parameters (mode/strength/
    // reach/contain). The room SCAN itself is always live/device-local and never
    // saved; only how the fractal scrunches travels with the scene. (Reverses the
    // earlier envScrunchStaysDeviceLocal decision — TECH_DEBT #14 — so a bounded
    // scene can carry its scrunch look.)
    var envScrunchEnabled: Bool?          // Scrunch to Surroundings on/off
    var envScrunchMode: Int?              // 0 = Scrunch (bulge), 1 = Shell
    var envScrunchStrength: Float?        // 0…1 blend toward the scrunched field
    var envScrunchReach: Float?           // engage band / shell thickness, meters
    var envScrunchContain: Int?           // 0 = off, 1 = hard clip, 2 = soft blend
    var envScrunchContainFeather: Float?  // soft-blend feather half-width, meters
    var platformRadius: Float?            // DisplayConfig — glass-floor size
    var cellShadingEnabled: Bool?         // ColorConfig — toon shading on/off
    var cellShadingLevels: Float?         // ColorConfig — toon banding levels
    var aoStrength: Float?                // ColorConfig — ambient-occlusion blend (0 = old flat ambient)
    var tonemapStrength: Float?           // ColorConfig — filmic (ACES) tonemap blend (0 = old plain clamp)
    var lightVariationRate: Float?        // LightingConfig — master time-variation speed
    var beatFlashEffect: BeatFlashEffect?       // LightingConfig — beat-driven flash
    var polarRotationEffect: PolarRotationEffect? // LightingConfig — polar-angle drift
    var juliaDriftEffect: JuliaDriftEffect?       // LightingConfig — Julia-C orbit
    var safetyBubbleFadeEnabled: Bool?    // SafetyBubbleConfig — edge fade on/off
    var safetyBubbleFadeWidth: Float?     // SafetyBubbleConfig — edge fade width

    enum CodingKeys: String, CodingKey {
        case id, name, tags, platformVisibility, categoryPath, jumpingOff, createdAt, updatedAt, thumbnailData, rating
        case fractalIterations, maxRaySteps, colorMix, colorIterations, position, scale
        case fractalType, colorScheme, colorSchemeSaturation, colorSchemeContrast, colorSchemeGamma
        case colorSchemeVibrance, colorSchemeCurve, colorSchemeShadows, colorSchemeHighlights
        case minDistance, fractalScale, foldingLimit, sphereRadius, formulaParamValues
        case worldRotationX, worldRotationY, worldRotationZ, worldRotationW, detailScale
        case resolutionScale, tileSize, safetyBubbleEnabled, safetyBubbleRadius, safetyBubbleShape, safetyBubbleBlend
        // Space module (domain transforms)
        case sphericalInversionMode, sphericalInversionRadius
        case sphereProjectionEnabled, sphereProjectionBlend, sphereProjectionRadius
        case deIterationMismatch
        case spaceWarpOps
        // v2.0 modular lighting effects
        case spotlightBrightness
        case lightMotionSpeed
        case surfaceEffect
        case simpleAmbientFill
        case lightingMode, lightingPreset, hueRotationEffect, pulseEffect, glowEffect, bloomEffect, edgeDetectionEffect, convolutionEffect, fogEffect, gradientCycleEffect, linearRailEffect
        // Color scheme auto-transition
        case colorSchemeAutoTransition, colorSchemeAutoInterval, colorSchemeTransitionDuration
        // v2.1 gradient coloring system
        case gradientState, lightingSoftness
        case musicReactiveMappings  // legacy — mappings only
        case audioReactiveConfig    // canonical — full config
        case embeddedFormula        // optional self-contained DE shader payload
        case schemaVersion, modules, sceneState, canonicalStateOnly // canonical state + legacy module layer
        // Additional scene state (previously dropped on save)
        case platformEnabled, platformRadius
        case mixedModeScene, boundingShapeEnabled, boundingShapeRadius, boundingShapeFogEnabled
        case boundingShapeFogMode, boundingShapeShadowDepth, boundingShapeType
        case boundToSpaceEnabled, boundToSpaceMode, boundSpaceWidth, boundSpaceDepth, boundSpaceHeight
        case boundAmbientStrength
        case envScrunchEnabled, envScrunchMode, envScrunchStrength, envScrunchReach
        case envScrunchContain, envScrunchContainFeather
        case cellShadingEnabled, cellShadingLevels, aoStrength, tonemapStrength
        case lightVariationRate, beatFlashEffect, polarRotationEffect, juliaDriftEffect
        case safetyBubbleFadeEnabled, safetyBubbleFadeWidth
        case handAttraction
    }
    
    init(id: UUID = UUID(), name: String, createdAt: Date = Date(), updatedAt: Date? = nil, thumbnailData: Data? = nil) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.thumbnailData = thumbnailData
    }

    /// One typed compatibility schema owns flat-field I/O and canonical export
    /// projection. Format migrations and restore policy remain explicit below.
    private struct LegacySceneField: Sendable {
        let decode: @Sendable (inout FractalPreset, KeyedDecodingContainer<CodingKeys>, SceneState?) throws -> Void
        let encode: @Sendable (FractalPreset, inout KeyedEncodingContainer<CodingKeys>) throws -> Void
        let capture: @Sendable (inout FractalPreset, SceneState) -> Void

        init<Value: Codable & Sendable>(
            required key: CodingKeys,
            _ path: WritableKeyPath<FractalPreset, Value> & Sendable,
            canonical: KeyPath<SceneState, Value> & Sendable
        ) {
            decode = { preset, container, state in
                let value = try container.decodeIfPresent(Value.self, forKey: key)
                    ?? state?[keyPath: canonical] ?? preset[keyPath: path]
                preset[keyPath: path] = value
            }
            encode = { preset, container in try container.encode(preset[keyPath: path], forKey: key) }
            capture = { $0[keyPath: path] = $1[keyPath: canonical] }
        }

        init<Value: Codable & Sendable>(
            optional key: CodingKeys,
            _ path: WritableKeyPath<FractalPreset, Value?> & Sendable,
            canonical: (KeyPath<SceneState, Value> & Sendable)? = nil
        ) {
            decode = { preset, container, _ in
                preset[keyPath: path] = try container.decodeIfPresent(Value.self, forKey: key)
            }
            encode = { preset, container in try container.encodeIfPresent(preset[keyPath: path], forKey: key) }
            capture = { preset, state in
                if let canonical { preset[keyPath: path] = state[keyPath: canonical] }
            }
        }

        init<Value: Codable & Sendable>(
            defaulted key: CodingKeys,
            _ path: WritableKeyPath<FractalPreset, Value?> & Sendable,
            canonical: (KeyPath<SceneState, Value> & Sendable)? = nil,
            fallback: Value,
            inheritCanonical: Bool = true
        ) {
            decode = { preset, container, state in
                preset[keyPath: path] = try container.decodeIfPresent(Value.self, forKey: key)
                    ?? (inheritCanonical ? canonical.flatMap { state?[keyPath: $0] } : nil) ?? fallback
            }
            encode = { preset, container in try container.encodeIfPresent(preset[keyPath: path], forKey: key) }
            capture = { preset, state in
                if let canonical { preset[keyPath: path] = state[keyPath: canonical] }
            }
        }
    }

    private static let legacySceneFields: [LegacySceneField] = [
        LegacySceneField(required: .fractalIterations, \.fractalIterations, canonical: \SceneState.quality.baseFractalIterations),
        LegacySceneField(required: .maxRaySteps, \.maxRaySteps, canonical: \SceneState.quality.baseMaxRaySteps),
        LegacySceneField(required: .colorMix, \.colorMix, canonical: \SceneState.color.colorMix),
        LegacySceneField(required: .colorIterations, \.colorIterations, canonical: \SceneState.color.colorIterations),
        LegacySceneField(required: .position, \.position, canonical: \SceneState.geometry.position),
        LegacySceneField(required: .scale, \.scale, canonical: \SceneState.geometry.scale),
        LegacySceneField(required: .fractalType, \.fractalType, canonical: \SceneState.geometry.fractalType),
        LegacySceneField(required: .colorScheme, \.colorScheme, canonical: \SceneState.color.colorScheme),
        LegacySceneField(required: .colorSchemeSaturation, \.colorSchemeSaturation, canonical: \SceneState.color.colorSchemeSaturation),
        LegacySceneField(required: .colorSchemeContrast, \.colorSchemeContrast, canonical: \SceneState.color.colorSchemeContrast),
        LegacySceneField(required: .colorSchemeGamma, \.colorSchemeGamma, canonical: \SceneState.color.colorSchemeGamma),
        LegacySceneField(defaulted: .colorSchemeVibrance, \.colorSchemeVibrance, canonical: \SceneState.color.colorSchemeVibrance, fallback: 0.8),
        LegacySceneField(defaulted: .colorSchemeCurve, \.colorSchemeCurve, canonical: \SceneState.color.colorSchemeCurve, fallback: 0.0),
        LegacySceneField(defaulted: .colorSchemeShadows, \.colorSchemeShadows, canonical: \SceneState.color.colorSchemeShadows, fallback: -0.018),
        LegacySceneField(defaulted: .colorSchemeHighlights, \.colorSchemeHighlights, canonical: \SceneState.color.colorSchemeHighlights, fallback: 0.02),
        LegacySceneField(required: .minDistance, \.minDistance, canonical: \SceneState.geometry.minDistance),
        LegacySceneField(required: .fractalScale, \.fractalScale, canonical: \SceneState.geometry.fractalScale),
        LegacySceneField(required: .foldingLimit, \.foldingLimit, canonical: \SceneState.geometry.foldingLimit),
        LegacySceneField(required: .sphereRadius, \.sphereRadius, canonical: \SceneState.geometry.sphereRadius),
        LegacySceneField(optional: .resolutionScale, \.resolutionScale),
        LegacySceneField(optional: .worldRotationX, \.worldRotationX, canonical: \SceneState.geometry.worldRotation.imag.x),
        LegacySceneField(optional: .worldRotationY, \.worldRotationY, canonical: \SceneState.geometry.worldRotation.imag.y),
        LegacySceneField(optional: .worldRotationZ, \.worldRotationZ, canonical: \SceneState.geometry.worldRotation.imag.z),
        LegacySceneField(optional: .worldRotationW, \.worldRotationW, canonical: \SceneState.geometry.worldRotation.real),
        LegacySceneField(optional: .detailScale, \.detailScale, canonical: \SceneState.geometry.detailScale),
        LegacySceneField(optional: .safetyBubbleEnabled, \.safetyBubbleEnabled, canonical: \SceneState.safetyBubble.enabled),
        LegacySceneField(optional: .safetyBubbleRadius, \.safetyBubbleRadius, canonical: \SceneState.safetyBubble.radius),
        LegacySceneField(optional: .safetyBubbleShape, \.safetyBubbleShape, canonical: \SceneState.safetyBubble.shape),
        LegacySceneField(optional: .safetyBubbleBlend, \.safetyBubbleBlend, canonical: \SceneState.safetyBubble.strength),
        LegacySceneField(optional: .sphericalInversionMode, \.sphericalInversionMode, canonical: \SceneState.display.sphericalInversionMode),
        LegacySceneField(optional: .sphericalInversionRadius, \.sphericalInversionRadius, canonical: \SceneState.display.sphericalInversionRadius),
        LegacySceneField(optional: .sphereProjectionEnabled, \.sphereProjectionEnabled, canonical: \SceneState.display.sphereProjectionEnabled),
        LegacySceneField(optional: .sphereProjectionBlend, \.sphereProjectionBlend, canonical: \SceneState.display.sphereProjectionBlend),
        LegacySceneField(optional: .sphereProjectionRadius, \.sphereProjectionRadius, canonical: \SceneState.display.sphereProjectionRadius),
        LegacySceneField(optional: .deIterationMismatch, \.deIterationMismatch, canonical: \SceneState.display.deIterationMismatch),
        LegacySceneField(optional: .spotlightBrightness, \.spotlightBrightness, canonical: \SceneState.display.spotlightBrightness),
        LegacySceneField(optional: .lightMotionSpeed, \.lightMotionSpeed, canonical: \SceneState.display.lightMotionSpeed),
        LegacySceneField(optional: .surfaceEffect, \.surfaceEffect, canonical: \SceneState.display.resolvedSurfaceEffect),
        LegacySceneField(optional: .simpleAmbientFill, \.simpleAmbientFill, canonical: \SceneState.display.simpleAmbientFill),
        LegacySceneField(optional: .lightingMode, \.lightingMode, canonical: \SceneState.display.lightingMode),
        LegacySceneField(optional: .lightingPreset, \.lightingPreset, canonical: \SceneState.lighting.lightingPreset),
        LegacySceneField(optional: .hueRotationEffect, \.hueRotationEffect, canonical: \SceneState.lighting.hueRotationEffect),
        LegacySceneField(optional: .pulseEffect, \.pulseEffect, canonical: \SceneState.lighting.pulseEffect),
        LegacySceneField(optional: .glowEffect, \.glowEffect, canonical: \SceneState.lighting.glowEffect),
        LegacySceneField(optional: .bloomEffect, \.bloomEffect, canonical: \SceneState.lighting.bloomEffect),
        LegacySceneField(optional: .edgeDetectionEffect, \.edgeDetectionEffect, canonical: \SceneState.lighting.edgeDetectionEffect),
        LegacySceneField(optional: .convolutionEffect, \.convolutionEffect, canonical: \SceneState.lighting.convolutionEffect),
        LegacySceneField(optional: .fogEffect, \.fogEffect, canonical: \SceneState.lighting.fogEffect),
        LegacySceneField(optional: .gradientCycleEffect, \.gradientCycleEffect, canonical: \SceneState.lighting.gradientCycleEffect),
        LegacySceneField(optional: .linearRailEffect, \.linearRailEffect, canonical: \SceneState.lighting.linearRailEffect),
        LegacySceneField(optional: .colorSchemeAutoTransition, \.colorSchemeAutoTransition, canonical: \SceneState.color.colorSchemeAutoTransition),
        LegacySceneField(optional: .colorSchemeAutoInterval, \.colorSchemeAutoInterval, canonical: \SceneState.color.colorSchemeAutoInterval),
        LegacySceneField(optional: .colorSchemeTransitionDuration, \.colorSchemeTransitionDuration, canonical: \SceneState.color.colorSchemeTransitionDuration),
        LegacySceneField(optional: .gradientState, \.gradientState, canonical: \SceneState.color.gradientState),
        LegacySceneField(optional: .lightingSoftness, \.lightingSoftness, canonical: \SceneState.color.lightingSoftness),
        LegacySceneField(optional: .platformEnabled, \.platformEnabled, canonical: \SceneState.display.platformEnabled),
        LegacySceneField(optional: .mixedModeScene, \.mixedModeScene),
        LegacySceneField(optional: .boundingShapeEnabled, \.boundingShapeEnabled, canonical: \SceneState.quality.boundingShapeEnabled),
        LegacySceneField(optional: .boundingShapeRadius, \.boundingShapeRadius, canonical: \SceneState.quality.boundingShapeRadius),
        LegacySceneField(optional: .boundingShapeFogMode, \.boundingShapeFogMode, canonical: \SceneState.quality.boundingShapeFogMode),
        LegacySceneField(optional: .boundingShapeShadowDepth, \.boundingShapeShadowDepth, canonical: \SceneState.quality.boundingShapeShadowDepth),
        LegacySceneField(optional: .boundingShapeType, \.boundingShapeType, canonical: \SceneState.quality.boundingShapeType),
        LegacySceneField(optional: .boundToSpaceEnabled, \.boundToSpaceEnabled, canonical: \SceneState.quality.boundToSpaceEnabled),
        LegacySceneField(optional: .boundToSpaceMode, \.boundToSpaceMode, canonical: \SceneState.quality.boundToSpaceMode),
        LegacySceneField(optional: .boundSpaceWidth, \.boundSpaceWidth, canonical: \SceneState.quality.boundSpaceWidth),
        LegacySceneField(optional: .boundSpaceDepth, \.boundSpaceDepth, canonical: \SceneState.quality.boundSpaceDepth),
        LegacySceneField(optional: .boundSpaceHeight, \.boundSpaceHeight, canonical: \SceneState.quality.boundSpaceHeight),
        LegacySceneField(optional: .boundAmbientStrength, \.boundAmbientStrength, canonical: \SceneState.quality.boundAmbientStrength),
        LegacySceneField(optional: .envScrunchEnabled, \.envScrunchEnabled, canonical: \SceneState.quality.envScrunchEnabled),
        LegacySceneField(optional: .envScrunchMode, \.envScrunchMode, canonical: \SceneState.quality.envScrunchMode),
        LegacySceneField(optional: .envScrunchStrength, \.envScrunchStrength, canonical: \SceneState.quality.envScrunchStrength),
        LegacySceneField(optional: .envScrunchReach, \.envScrunchReach, canonical: \SceneState.quality.envScrunchReach),
        LegacySceneField(optional: .envScrunchContain, \.envScrunchContain, canonical: \SceneState.quality.envScrunchContain),
        LegacySceneField(optional: .envScrunchContainFeather, \.envScrunchContainFeather, canonical: \SceneState.quality.envScrunchContainFeather),
        LegacySceneField(optional: .platformRadius, \.platformRadius, canonical: \SceneState.display.platformRadius),
        LegacySceneField(optional: .cellShadingEnabled, \.cellShadingEnabled, canonical: \SceneState.color.cellShadingEnabled),
        LegacySceneField(optional: .cellShadingLevels, \.cellShadingLevels, canonical: \SceneState.color.cellShadingLevels),
        LegacySceneField(defaulted: .aoStrength, \.aoStrength, canonical: \SceneState.color.aoStrength, fallback: 0.0, inheritCanonical: false),
        LegacySceneField(defaulted: .tonemapStrength, \.tonemapStrength, canonical: \SceneState.color.tonemapStrength, fallback: 0.0, inheritCanonical: false),
        LegacySceneField(optional: .lightVariationRate, \.lightVariationRate, canonical: \SceneState.lighting.lightVariationRate),
        LegacySceneField(optional: .beatFlashEffect, \.beatFlashEffect, canonical: \SceneState.lighting.beatFlashEffect),
        LegacySceneField(optional: .polarRotationEffect, \.polarRotationEffect, canonical: \SceneState.lighting.polarRotationEffect),
        LegacySceneField(optional: .juliaDriftEffect, \.juliaDriftEffect, canonical: \SceneState.lighting.juliaDriftEffect),
        LegacySceneField(optional: .safetyBubbleFadeEnabled, \.safetyBubbleFadeEnabled, canonical: \SceneState.safetyBubble.fadeEnabled),
        LegacySceneField(optional: .safetyBubbleFadeWidth, \.safetyBubbleFadeWidth, canonical: \SceneState.safetyBubble.fadeWidth),
        LegacySceneField(optional: .handAttraction, \.handAttraction, canonical: \SceneState.handAttraction),
    ]

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var decodedSceneState = try container.decodeIfPresent(SceneState.self, forKey: .sceneState)
        let explicitlyCanonicalOnly = try container.decodeIfPresent(Bool.self, forKey: .canonicalStateOnly) ?? false
        let hasLegacyCore = container.contains(.fractalIterations)
            && container.contains(.maxRaySteps)
            && container.contains(.colorMix)
            && container.contains(.colorIterations)
            && container.contains(.position)
            && container.contains(.scale)
        let decodedID = try container.decode(UUID.self, forKey: .id)
        let decodedName = try container.decode(String.self, forKey: .name)
        let rawTags = try container.decodeIfPresent([String].self, forKey: .tags) ?? []
        // Reserved visibility tags are a legacy encoding of `platformVisibility`:
        // strip them from the user-facing tag list now that the field is
        // authoritative, and derive the field when an older file only has tags.
        let decodedPlatformVisibility = try container.decodeIfPresent(PlatformVisibility.self, forKey: .platformVisibility)
            ?? PlatformVisibility.fromLegacyTags(rawTags)
        let decodedCategoryPath = try container.decodeIfPresent([String].self, forKey: .categoryPath)
        let decodedJumpingOff = try container.decodeIfPresent(Bool.self, forKey: .jumpingOff)
        let decodedCreatedAt = try container.decode(Date.self, forKey: .createdAt)
        let decodedUpdatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? decodedCreatedAt
        let decodedThumbnailData = try container.decodeIfPresent(Data.self, forKey: .thumbnailData)
        let decodedRating = try container.decodeIfPresent(Int.self, forKey: .rating) ?? 0
        self.init(id: decodedID, name: decodedName, createdAt: decodedCreatedAt,
                  updatedAt: decodedUpdatedAt, thumbnailData: decodedThumbnailData)
        tags = rawTags.filter { !PlatformVisibility.isReservedTag($0) }
        platformVisibility = decodedPlatformVisibility
        categoryPath = decodedCategoryPath
        jumpingOff = decodedJumpingOff
        rating = decodedRating
        for field in Self.legacySceneFields {
            try field.decode(&self, container, decodedSceneState)
        }
        // Peek the raw fractalType marker BEFORE it maps through the alias so we
        // can detect a legacy "mandelboxSphereProjection" scene. The type itself
        // decodes to `.mandelbox` (FractalModelType back-compat alias); the
        // sphere-projection fields are filled below from params[4]/[5].
        let legacyMandelboxSphereProjection: Bool = {
            if let str = try? container.decode(String.self, forKey: .fractalType) {
                return str == "mandelboxSphereProjection"
            }
            if let raw = try? container.decode(Int32.self, forKey: .fractalType) {
                return raw == 21
            }
            return false
        }()
        formulaParamValues = try container.decodeIfPresent([Float].self, forKey: .formulaParamValues)
            ?? decodedSceneState.map { state in
                (0..<16).map { FormulaCatalog.getParam(state.geometry.formulaParams, index: $0) }
            }
        let decodedTileSize = try container.decodeIfPresent(Int.self, forKey: .tileSize)
        tileSize = decodedTileSize == 2 ? nil : decodedTileSize  // Old "Quad Shared" mode removed → degrade to fragment

        // Space module (domain transforms) — optional; older files have none.
        // Heal repeat groups split by an interloper op — external files can't be
        // trusted to keep one groupID contiguous (see `normalizingGroupContiguity`).
        spaceWarpOps = try container.decodeIfPresent([SpaceWarpOpValue].self, forKey: .spaceWarpOps)?
            .normalizingGroupContiguity()

        // Legacy "mandelboxSphereProjection" migration: the dedicated MSP type read
        // the projection blend/radius from formula params[4]/[5] and always projected.
        // Base Mandelbox reproduces the identical look via the Space-tab "Sphere
        // Projection" control (DisplayConfig.sphereProjection*), so turn it on and
        // seed blend/radius from params[4]/[5] — but only when the scene didn't
        // already carry its own sphere-projection values (don't double-apply / stomp
        // a newer explicit format).
        if legacyMandelboxSphereProjection,
           sphereProjectionEnabled == nil,
           sphereProjectionBlend == nil,
           sphereProjectionRadius == nil,
           let vals = formulaParamValues, vals.count > 5 {
            sphereProjectionEnabled = true
            sphereProjectionBlend = vals[4]
            sphereProjectionRadius = vals[5]
            // CRITICAL: the dedicated MSP type read its Mandelbox SHAPE from formula
            // params[0..3] (MinDistance/FoldingLimit/SphereRadius/Scale); the
            // top-level minDistance/foldingLimit/sphereRadius/fractalScale stayed at
            // catalog defaults (0.8/1/0.5/2.8) and were never the real shape. Base
            // Mandelbox reads its shape from those top-level fields, so without this
            // copy a migrated scene renders a DEFAULT box with projection instead of
            // the saved form. (Faithful only when MinDistance ≥ 0 — base Mandelbox
            // forces the DE denominator positive, so negative-MinDistance scenes
            // can't be reproduced without the old formula.)
            minDistance = vals[0]
            foldingLimit = vals[1]
            sphereRadius = vals[2]
            fractalScale = vals[3]
        }

        // v2.0 modular lighting effects
        
        // Color scheme auto-transition
        
        // v2.1 gradient coloring system
        // Decode legacy mappings-only field (still needed to populate audioReactiveConfig
        // when reading files written by older builds that predate audioReactiveConfig).
        musicReactiveMappings = try container.decodeIfPresent([MusicReactiveMapping].self, forKey: .musicReactiveMappings)
            .map { MusicReactiveMapping.migrateLegacy($0) }

        // Full config (written by current builds). Fall back to migrating from legacy
        // musicReactiveMappings so older files regain their mappings without data loss.
        if let fullConfig = try container.decodeIfPresent(AudioReactiveConfig.self, forKey: .audioReactiveConfig) {
            audioReactiveConfig = fullConfig
        } else if let legacyMappings = musicReactiveMappings, !legacyMappings.isEmpty {
            var migrated = AudioReactiveConfig()
            migrated.musicReactiveMappings = legacyMappings
            migrated.fractalAudioReactiveEnabled = true
            audioReactiveConfig = migrated
        } else {
            audioReactiveConfig = nil
        }

        if let formula = try container.decodeIfPresent(EmbeddedFormula.self, forKey: .embeddedFormula) {
            try formula.validate()
            // Only a fractal DE drives FractalModelType.custom; a space-warp
            // effect rides whatever fractalType was decoded.
            if let primitive = formula.bundledConstructionPrimitiveKind {
                // Migration belongs at the decode boundary. Current primitive
                // slots already contain the selector; never replace authored
                // dimensions (or rotations) with the bundled defaults.
                func migrated(_ values: [Float]?) -> FormulaParams {
                    var result = primitive.bundledFormulaParams
                    for parameter in formula.params {
                        let value = values.flatMap { parameter.index < $0.count ? $0[parameter.index] : nil }
                            ?? parameter.default
                        FormulaCatalog.setParam(&result, index: parameter.index + 1, value: value)
                    }
                    return result
                }
                if fractalType != .constructionPrimitive {
                    let params = migrated(formulaParamValues)
                    formulaParamValues = (0..<16).map { FormulaCatalog.getParam(params, index: $0) }
                }
                fractalType = .constructionPrimitive
                if var geometry = decodedSceneState?.geometry,
                   geometry.fractalType != .constructionPrimitive {
                    let old = geometry.formulaParams
                    let params = migrated((0..<16).map { FormulaCatalog.getParam(old, index: $0) })
                    // Only the parameter layout changed; preserve shared ABI fields.
                    for index in 0..<16 {
                        FormulaCatalog.setParam(&geometry.formulaParams, index: index,
                                                value: FormulaCatalog.getParam(params, index: index))
                    }
                    geometry.fractalType = .constructionPrimitive
                    decodedSceneState?.geometry = geometry
                }
            } else if formula.effectKind == .fractal {
                fractalType = .custom
            }
            embeddedFormula = formula
        } else {
            embeddedFormula = nil
        }

        // Module layer (typed/keyed params). Optional — older scenes have none.
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion)
        modules = try container.decodeIfPresent([String: ModuleParamBlock].self, forKey: .modules)
        sceneState = decodedSceneState
        appliesLegacyFlatFields = !explicitlyCanonicalOnly && (decodedSceneState == nil || hasLegacyCore)

        // Additional scene state (previously dropped) — all optional/backward-compatible.
        boundingShapeFogEnabled = try container.decodeIfPresent(Bool.self, forKey: .boundingShapeFogEnabled)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        for field in Self.legacySceneFields { try field.encode(self, &container) }
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        // Emit the legacy reserved tag alongside the field for one release, so
        // builds that predate `platformVisibility` still classify the file.
        var encodedTags = tags
        if let legacyTag = platformVisibility?.legacyTag,
           !encodedTags.contains(where: { $0.caseInsensitiveCompare(legacyTag) == .orderedSame }) {
            encodedTags.insert(legacyTag, at: 0)
        }
        try container.encode(encodedTags, forKey: .tags)
        try container.encodeIfPresent(platformVisibility, forKey: .platformVisibility)
        try container.encodeIfPresent(categoryPath, forKey: .categoryPath)
        try container.encodeIfPresent(jumpingOff, forKey: .jumpingOff)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(updatedAt, forKey: .updatedAt)
        try container.encodeIfPresent(thumbnailData, forKey: .thumbnailData)
        try container.encode(rating, forKey: .rating)
        try container.encodeIfPresent(formulaParamValues, forKey: .formulaParamValues)
        try container.encodeIfPresent(tileSize, forKey: .tileSize)

        // Space module (domain transforms)
        try container.encodeIfPresent(spaceWarpOps, forKey: .spaceWarpOps)

        // v2.0 modular lighting effects
        
        // Color scheme auto-transition
        
        // v2.1 gradient coloring system
        // Write full config (canonical) and flat mappings (legacy compat for older builds).
        try container.encodeIfPresent(audioReactiveConfig, forKey: .audioReactiveConfig)
        try container.encodeIfPresent(audioReactiveConfig?.musicReactiveMappings ?? musicReactiveMappings,
                                      forKey: .musicReactiveMappings)
        try container.encodeIfPresent(embeddedFormula, forKey: .embeddedFormula)

        // Module layer (typed/keyed params)
        try container.encodeIfPresent(schemaVersion, forKey: .schemaVersion)
        try container.encodeIfPresent(modules, forKey: .modules)
        try container.encodeIfPresent(sceneState, forKey: .sceneState)
        if !appliesLegacyFlatFields {
            try container.encode(true, forKey: .canonicalStateOnly)
        }

        // Additional scene state (previously dropped on save)
    }
    
    // MARK: - Function Constant Derivation
    
    /// Derives optimal shader function constants from this preset's settings.
    /// This enables the Metal compiler to specialize shaders for this preset,
    /// eliminating unused code paths and enabling loop unrolling.
    ///
    /// The derived constants include:
    /// - `fractalIterations`: Enables Map() loop unrolling
    /// - `shadowIterations`: The designed reduced secondary (shadow/AO) count
    /// - `maxRaySteps`: Enables raymarch loop optimization
    /// - `neonModeEnabled`: Eliminates neon orbit tracking when false
    /// - `colorIterations`: Enables color loop unrolling
    /// - `safetyBubbleEnabled`: Eliminates bubble distance check when false
    ///
    /// Usage:
    /// ```swift
    /// let config = preset.deriveFunctionConstants()
    /// let pipeline = try Renderer.buildSpecializedPipeline(config: config, ...)
    /// ```
    func deriveFunctionConstants() -> (
        fractalIterations: Int32,
        shadowIterations: Int32,
        maxRaySteps: Int32,
        neonModeEnabled: Bool,
        colorIterations: Int32,
        safetyBubbleEnabled: Bool,
        qualityMode: Int32,
        mandelbulbPower: Int32?
    ) {
        // Derive quality mode from iteration count
        let qualityMode: Int32
        switch fractalIterations {
        case 0...7: qualityMode = 2   // Low
        case 8...9: qualityMode = 1   // Medium
        default: qualityMode = 0      // High
        }

        let mandelbulbPower: Int32? = {
            guard fractalType == .mandelbulb,
                  let rawPower = formulaParamValues?.first else { return nil }
            return FormulaCatalog.specializedMandelbulbPower(rawPower: rawPower)
        }()

        return (
            fractalIterations: Int32(fractalIterations),
            // Shader-equivalent reduced secondary count — the previous
            // `fractalIterations - 2` bake defeated the reduced-iteration
            // design (shadows/AO ran ~2.5× the designed cost, M10).
            shadowIterations: reducedSecondaryIterationsForShader(
                iterations: Int(fractalIterations),
                fractalType: fractalType,
                forShadow: true),
            maxRaySteps: Int32(maxRaySteps),
            neonModeEnabled: colorScheme.isNeonMode,
            colorIterations: Int32(colorIterations),
            safetyBubbleEnabled: safetyBubbleEnabled ?? true,
            qualityMode: qualityMode,
            mandelbulbPower: mandelbulbPower
        )
    }
    
    /// Effective safety-bubble bake for this preset. Mirrors the renderer's
    /// `effectiveSafetyBubbleEnabled` for every formula so the
    /// preset-built pipeline and `selectPipeline` agree on the baked FC and key.
    var effectiveSafetyBubbleEnabled: Bool {
        safetyBubbleEnabled ?? true
    }

    /// Whether this preset needs the space-warp seam compiled in (FC_HAS_SPACEWARP).
    /// Conservative: any transform stack OR a custom library (which may carry a
    /// `.threshfx` warp) keeps it ON. Only a pure built-in with an empty stack bakes
    /// it OFF, letting the whole warp path dead-code-eliminate. Over-approximation
    /// only ever costs the optimization, never correctness (mirrors the renderer's
    /// live derivation in `selectPipeline`, which is authoritative per frame).
    var effectiveHasSpaceWarp: Bool {
        !(spaceWarpOps?.isEmpty ?? true) || fractalType == .custom || embeddedFormula != nil
    }

    /// Returns a unique key for pipeline caching based on function constants.
    /// Presets with identical function constant values can share pipelines.
    ///
    /// Uses the same typed identity as live fragment selection. Device feature
    /// toggles remain runtime-controlled in the prewarmed variant; selection can
    /// use it immediately while the exact frame variant compiles.
    var pipelineCacheKey: String {
        FragmentPipelineIdentity(preset: self).cacheKey
    }

    /// Create a preset from current render settings
    var resolvedSurfaceEffect: SurfaceEffectConfig {
        surfaceEffect ?? sceneState?.display.surfaceEffect ?? ((lightingMode ?? sceneState?.display.lightingMode) == .simple ? .simple(ambient: simpleAmbientFill ?? sceneState?.display.simpleAmbientFill ?? 0.16) : .standard)
    }

    static func fromSettings(_ settings: RenderSettings, name: String, id: UUID = UUID(), createdAt: Date = Date(), thumbnailData: Data? = nil, embeddedFormula: EmbeddedFormula? = nil) -> FractalPreset {
        var preset = FractalPreset(id: id, name: name, createdAt: createdAt, thumbnailData: thumbnailData)
        let state = SceneState(capturing: settings)
        for field in Self.legacySceneFields { field.capture(&preset, state) }

        // Shape conversion and legacy migration are explicit; scalar domain
        // projections above all come from the same atomic canonical snapshot.
        preset.formulaParamValues = (0..<16).map { FormulaCatalog.getParam(state.geometry.formulaParams, index: $0) }
        preset.resolutionScale = state.quality.resolutionScale
        preset.tileSize = state.quality.tileSize
        let warpOps = state.space.warpStack
        preset.spaceWarpOps = warpOps.isEmpty ? nil : warpOps
        preset.audioReactiveConfig = state.audioReactive
        preset.musicReactiveMappings = state.audioReactive.musicReactiveMappings
        // A warp stays on the selected built-in fractal; only a DE selects custom.
        preset.embeddedFormula = embeddedFormula
        preset.schemaVersion = Self.currentSchemaVersion
        preset.sceneState = state
        return preset
    }

    /// Apply this preset without allowing scene-driven mutations to rewrite the
    /// user's persisted device preferences. `scope: .session` is used for exact
    /// preview rollback and relaunch checkpoints; ordinary shared scenes use the
    /// comfort-preserving `.scene` policy.
    func apply(to settings: RenderSettings,
               includePerformance: Bool = true,
               resetEnvironment: Bool = false,
               scope: SceneRestoreScope = .scene) {
        settings.withSceneReplacement {
            let previousRaySteps = settings.baseMaxRaySteps
            applyWithoutPersistence(
                to: settings,
                includePerformance: includePerformance,
                resetEnvironment: resetEnvironment,
                scope: scope
            )
            settings.surfaceEffect = resolvedSurfaceEffect
            settings.selectFormulaShader(embeddedFormula)
            if scope == .scene {
                settings.baseMaxRaySteps = QualityPreset.sceneRaySteps(
                    settings.baseMaxRaySteps, current: previousRaySteps, fractalType: settings.fractalType)
            }
        }
    }

    private func applyWithoutPersistence(to settings: RenderSettings,
                                         includePerformance: Bool,
                                         resetEnvironment: Bool,
                                         scope: SceneRestoreScope) {
        if resetEnvironment {
            settings.audioReactiveConfig = AudioReactiveConfig()
        }
        if scope == .scene {
            settings.resetSceneAnimationPhases()
        }

        // v3's canonical domain snapshot fills every scene-owned lane (including
        // fields the legacy flat format never knew about). The flat fields below
        // are still applied afterward so older files work and callers that edit a
        // decoded legacy property continue to get the expected override.
        sceneState?.apply(to: settings, includePerformance: includePerformance, scope: scope)
        if sceneState == nil {
            // Fields that did not exist in v1/v2 must still be authoritative so
            // an older scene cannot inherit motion/warps from whatever was loaded
            // immediately before it.
            settings.spaceWarpStrength = 0.0
            settings.spaceWarpOrigin = .zero
            settings.spaceWarpAxis = SIMD3<Float>(0, 1, 0)
            settings.infiniteZoomEnabled = false
            settings.infiniteZoomRate = 0.15
            settings.lightingPlay = false
            settings.shadowsEnabled = true
            settings.zoomFogCompensationEnabled = false
        }

        // A scene load must start from a CLEAN slate: live gesture offsets
        // (zoom/rotation/param nudges ride in _manualOffset* even outside
        // animation playback) and music offsets otherwise carry into the loaded
        // scene, so the same scene restores differently depending on what the
        // user did before. Clearing here is what makes apply reproducible.
        settings.clearAnimationManualOffsets()
        settings.clearAudioPlaybackOffsets()
        settings.setSpaceWarpAudioOffsets([:])

        // A canonical-only schema-3 document has no legacy compatibility
        // projection to layer. Applying synthesized/default flat values here
        // would immediately stomp the canonical domains we just restored.
        if sceneState != nil, !appliesLegacyFlatFields {
            if scope == .scene {
                applyPresentationIntent()
            }
            applyModuleOverrides(to: settings)
            return
        }

        settings.baseFractalIterations = fractalIterations
        settings.baseMaxRaySteps = maxRaySteps
        settings.colorMix = colorMix
        settings.colorIterations = colorIterations
        settings.position = position
        settings.scale = scale

        settings.fractalType = fractalType
        settings.transitionToColorScheme(colorScheme)
        settings.colorSchemeSaturation = colorSchemeSaturation
        settings.colorSchemeContrast = colorSchemeContrast
        settings.colorSchemeGamma = colorSchemeGamma
        settings.colorSchemeVibrance = colorSchemeVibrance ?? 0.0
        settings.colorSchemeCurve = colorSchemeCurve ?? 0.0
        settings.colorSchemeShadows = colorSchemeShadows ?? 0.0
        settings.colorSchemeHighlights = colorSchemeHighlights ?? 0.0
        
        settings.minDistance = minDistance
        settings.fractalScale = fractalScale
        settings.targetFractalScale = fractalScale
        settings.foldingLimit = foldingLimit
        settings.sphereRadius = sphereRadius
        
        // Restore formula params for all types (unified path). AUTHORITATIVE:
        // a scene without values means the type's defaults — never the previous
        // scene's parameters.
        var fp = fractalType.defaultFormulaParams()
        if let vals = formulaParamValues {
            for i in 0..<min(16, vals.count) {
                FormulaCatalog.setParam(&fp, index: i, value: vals[i])
            }
        }
        settings.formulaParams = fp
        
        // Also set target values for gesture-controlled parameters
        // This ensures smooth transitions when loading presets
        settings.setTargets(
            minDistance: minDistance,
            foldingLimit: foldingLimit,
            sphereRadius: sphereRadius,
            position: position
        )
        
        // Restore orientation and detail zoom (fall back to identity for older presets)
        if let rx = worldRotationX, let ry = worldRotationY,
           let rz = worldRotationZ, let rw = worldRotationW {
            let q = simd_quatf(ix: rx, iy: ry, iz: rz, r: rw)
            settings.worldRotation = q
            settings.targetWorldRotation = q
        } else {
            let identity = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
            settings.worldRotation = identity
            settings.targetWorldRotation = identity
        }
        let ds = detailScale ?? 1.0
        settings.detailScale = ds
        settings.targetDetailScale = ds
        
        let preservedResolutionScale = settings.resolutionScale
        if includePerformance {
            if let tileSize = tileSize {
                settings.tileSize = tileSize
            }
        }

        // Per-scene performance profile — AUTHORITATIVE (applies on every load,
        // No per-scene overrides: the device's own settings (and the user's
        // last chosen resolution) apply to every scene identically.
        settings.resolutionScale = preservedResolutionScale

        // The safety bubble is user-owned comfort state: users can disable it,
        // scenes cannot. A scene that uses the bubble as part of its authored
        // look applies its full bubble state, but a scene saved without it
        // must NOT silently disable (or reshape) the user's bubble on load.
        let shouldApplyBubble = (scope == .session)
            ? (safetyBubbleEnabled != nil)
            : (safetyBubbleEnabled == true)
        if shouldApplyBubble {
            if let safetyBubbleEnabled {
                settings.safetyBubbleEnabled = safetyBubbleEnabled
            }
            if let safetyBubbleRadius = safetyBubbleRadius {
                settings.safetyBubbleRadius = safetyBubbleRadius
            }
            if let safetyBubbleShape = safetyBubbleShape {
                settings.safetyBubbleShape = safetyBubbleShape
            }
            if let safetyBubbleBlend = safetyBubbleBlend {
                settings.safetyBubbleBlend = safetyBubbleBlend
            }
            // Bubble edge fade — get-only on RenderSettings, so restore through the
            // whole-config setter (reads current values set just above, mutates fade).
            if safetyBubbleFadeEnabled != nil || safetyBubbleFadeWidth != nil {
                var sb = settings.safetyBubbleConfig
                if let safetyBubbleFadeEnabled = safetyBubbleFadeEnabled {
                    sb.fadeEnabled = safetyBubbleFadeEnabled
                }
                if let safetyBubbleFadeWidth = safetyBubbleFadeWidth {
                    sb.fadeWidth = safetyBubbleFadeWidth
                }
                settings.safetyBubbleConfig = sb
            }
        }

        // Hand Attraction: scene-authored interaction feel — restore the whole
        // config (including its enabled state) when the scene saved one. Older
        // scenes without a config leave the user's current config untouched.
        if let handAttraction = handAttraction {
            settings.handAttractionConfig = handAttraction
        }

        // Space module (domain transforms) — AUTHORITATIVE like the sphere
        // projection below: a scene without the field means the default, never
        // the previous scene's inversion.
        settings.sphericalInversionMode = sphericalInversionMode ?? .off
        settings.sphericalInversionRadius = sphericalInversionRadius ?? 2.0
        // Sphere projection must be RESET (not left untouched) when the incoming
        // scene doesn't carry it — otherwise the previous scene's enabled state
        // leaks forward. Legacy MSP scenes now turn this ON via the migration above,
        // so a plain `if let` would persist projection into the next non-projection
        // scene. Treat a missing value as the DisplayConfig default (off, 1.0/1.0).
        settings.sphereProjectionEnabled = sphereProjectionEnabled ?? false
        settings.sphereProjectionBlend = sphereProjectionBlend ?? 1.0
        settings.sphereProjectionRadius = sphereProjectionRadius ?? 1.0
        // Same authoritative-reset rule: a scene without the mismatch field
        // means a correct DE, so clear any δ the previous scene left live.
        settings.deIterationMismatch = deIterationMismatch
            ?? ControlCatalog.deIterationMismatch.defaultValue

        // Composable domain-transform stack (Transformations section). A scene fully
        // defines its transforms, so apply AUTHORITATIVELY: nil/absent (an empty stack
        // or an older pre-transform scene) clears any transforms the previous scene
        // left live, instead of leaking them into this one.
        settings.spaceWarpStack = spaceWarpOps ?? []

        // Glass-floor platform — AUTHORITATIVE: absent means the defaults
        // (platform on at 1.888), never the previous scene's platform.
        settings.platformEnabled = platformEnabled ?? true
        settings.platformRadius = platformRadius ?? ControlCatalog.platformRadius.defaultValue

        // Bounding Shape (sphere) — a scene's explicit setting wins; otherwise
        // bounding follows the Mixed-immersion rule: scenes marked Mixed are
        // bounded, everything else is unbounded. (The user can still flip the
        // toggle live afterward — this only sets the state at scene load.)
        if let boundingShapeEnabled = boundingShapeEnabled {
            settings.boundingSphereSkipEnabled = boundingShapeEnabled
        } else {
            settings.boundingSphereSkipEnabled = (mixedModeScene == true)
        }
        // Bounding-shape knobs — AUTHORITATIVE to the declaration defaults
        // (the enabled flag above keeps its deliberate Mixed-immersion rule;
        // the legacy fogEnabled → Ghost Fade mapping is preserved).
        settings.boundingShapeRadius = boundingShapeRadius ?? 6.0
        if let boundingShapeFogMode = boundingShapeFogMode {
            settings.boundingShapeFogMode = boundingShapeFogMode
        } else if let boundingShapeFogEnabled = boundingShapeFogEnabled {
            settings.boundingShapeFogMode = boundingShapeFogEnabled ? 1 : 0
        } else {
            settings.boundingShapeFogMode = 0
        }
        settings.boundingShapeShadowDepth = boundingShapeShadowDepth ?? 0.35
        settings.boundingShapeType = boundingShapeType ?? 0.0
        // Bound to Space — AUTHORITATIVE to the declaration defaults. An
        // explicit saved value must survive scene switches; an older scene
        // without the field clears a previously-live room bound back to OFF.
        settings.boundToSpaceEnabled = boundToSpaceEnabled ?? false
        settings.boundToSpaceMode = boundToSpaceMode ?? 0
        settings.boundSpaceWidth = boundSpaceWidth ?? 4.0
        settings.boundSpaceDepth = boundSpaceDepth ?? 4.0
        settings.boundSpaceHeight = boundSpaceHeight ?? 2.5
        settings.boundAmbientStrength = boundAmbientStrength ?? 0.5
        // Environment Scrunch — AUTHORITATIVE to the QualityConfig defaults, like
        // every other bounding field: a scene without scrunch means scrunch OFF
        // (default), never the previous scene's. Only the parameters travel; the
        // scanned-room SDF grid is always live/device-local.
        settings.envScrunchEnabled = envScrunchEnabled ?? false
        settings.envScrunchMode = envScrunchMode ?? 0
        settings.envScrunchStrength = envScrunchStrength ?? 0.8
        settings.envScrunchReach = envScrunchReach ?? 0.75
        settings.envScrunchContain = envScrunchContain ?? 0
        settings.envScrunchContainFeather = envScrunchContainFeather ?? 0.1

        // Scene-driven immersion (visionOS). Only the explicit Mixed marker may
        // override the user's sticky presentation preference. Exact session
        // restores (last state / preview rollback) never change presentation.
        if scope == .scene {
            applyPresentationIntent()
        }

        // v2.0 modular lighting effects — AUTHORITATIVE: every field falls
        // back to its RenderSettings declaration default when absent, so an
        // older scene loads to a defined look instead of inheriting whatever
        // the previous scene left live. (The effect setters force
        // lightingPreset = .custom, matching the pre-existing restore order.)
        settings.spotlightBrightness = spotlightBrightness ?? 1
        settings.lightMotionSpeed = lightMotionSpeed ?? 1
        settings.simpleAmbientFill = simpleAmbientFill ?? 0.16
        settings.lightingMode = lightingMode ?? .animated
        settings.lightingPreset = lightingPreset ?? .off
        settings.hueRotationEffect = hueRotationEffect ?? .off
        settings.pulseEffect = pulseEffect ?? .off
        settings.glowEffect = glowEffect ?? .off
        settings.bloomEffect = bloomEffect ?? .off
        // Pre-field scene files could still select the dedicated Edge Detection
        // lighting preset. Preserve that authored outline; other missing fields
        // remain authoritatively OFF so the previous scene cannot leak through.
        settings.edgeDetectionEffect = edgeDetectionEffect
            ?? (lightingPreset ?? .off).effects().edge
        settings.convolutionEffect = convolutionEffect ?? .off
        // Fog is opt-in: a scene must explicitly save it enabled. Absent a
        // saved fogEffect, load with fog OFF so it never persists from the
        // previously-live scene (matches every other effect defaulting to .off).
        settings.fogEffect = fogEffect ?? .off
        settings.gradientCycleEffect = gradientCycleEffect ?? .off
        settings.linearRailEffect = linearRailEffect ?? .off
        settings.lightVariationRate = lightVariationRate ?? 0.5
        settings.beatFlashEffect = beatFlashEffect ?? .off
        settings.polarRotationEffect = polarRotationEffect ?? .off
        settings.juliaDriftEffect = juliaDriftEffect ?? .off

        // Color scheme auto-transition — authoritative.
        settings.colorSchemeAutoTransition = colorSchemeAutoTransition ?? false
        settings.colorSchemeAutoInterval = colorSchemeAutoInterval ?? 30.0
        settings.colorSchemeTransitionDuration = colorSchemeTransitionDuration ?? 2.0

        // v2.1 gradient coloring system — authoritative.
        settings.gradientState = gradientState ?? GradientState()
        settings.lightingSoftness = lightingSoftness ?? 0.35
        // Cell (toon) shading — authoritative.
        settings.cellShadingEnabled = cellShadingEnabled ?? false
        settings.cellShadingLevels = cellShadingLevels ?? 4.0
        settings.aoStrength = aoStrength ?? 0.0
        settings.tonemapStrength = tonemapStrength ?? 0.0
        // Vignette is canonical-domain-only. Legacy scenes predate the control
        // but were rendered with the historical fixed vignette, so restore its
        // historical-look default instead of leaking the previous scene's
        // authored value. A present SceneState already applied the saved value.
        if sceneState == nil {
            settings.vignetteStrength = ControlCatalog.vignetteStrength.defaultValue
        }
        if let arc = audioReactiveConfig {
            // Full config present (files saved by current builds): restore everything.
            settings.audioReactiveConfig = arc
        } else if let mappings = musicReactiveMappings, !mappings.isEmpty {
            // Legacy file (mappings-only): restore mappings and auto-enable.
            var audioConfig = settings.audioReactiveConfig
            audioConfig.musicReactiveMappings = mappings
            audioConfig.fractalAudioReactiveEnabled = true
            settings.audioReactiveConfig = audioConfig
        } else {
            // No audio state at all (pre-music scene): reset, so the previous
            // scene's mappings don't keep driving this one.
            settings.audioReactiveConfig = AudioReactiveConfig()
        }

        // === MODULE LAYER ===
        // Apply typed/keyed module params AFTER the flat fields, so a module can
        // refine a flat preset. Each param is capability-filtered against the
        // active fractal (e.g. sphere projection on an unsupported type is
        // skipped). No-op for older scenes that carry no `modules` block.
        applyModuleOverrides(to: settings)
    }

    private func applyPresentationIntent() {
        #if os(visionOS)
        Task { @MainActor in
            guard let app = AppModel.shared else { return }
            app.applySceneImmersionPreference(isMixedScene: mixedModeScene == true)
        }
        #endif
    }

    private func applyModuleOverrides(to settings: RenderSettings) {
        guard let modules else { return }
        for (rawKey, block) in modules {
            guard let key = ModuleKey(rawValue: rawKey) else { continue }
            ModuleRegistry.apply(key, block: block, to: settings)
        }
    }
    
    /// Get the thumbnail as a platform image.
    /// Uses ImageIO to downsample to display size, avoiding full-resolution decoding.
    private static let thumbnailMaxPixelSize: CGFloat = 240 // 120pt @2x
    nonisolated(unsafe) private static let thumbnailCache: NSCache<NSString, PlatformImage> = {
        let cache = NSCache<NSString, PlatformImage>()
        // Bound orphaned data-hash entries (old payloads keep their key until
        // evicted — content changes mint new keys).
        cache.countLimit = 256
        return cache
    }()

    static func clearThumbnailCache(for id: UUID) {
        thumbnailCache.removeObject(forKey: id.uuidString as NSString)
    }

    static func clearThumbnailCache() {
        thumbnailCache.removeAllObjects()
    }

    /// Decode thumbnail payloads into the shared digest cache, off the main
    /// actor. Scene-card bodies call `thumbnailImage` on the main thread
    /// during SwiftUI evaluation; with the cache warmed, a card's first
    /// render is a hit instead of an ImageIO decode. `NSCache` is thread-safe
    /// and every stored member is a value type, so this is callable from any
    /// isolation. Bounded by the cache's own `countLimit`.
    nonisolated static func prewarmThumbnailCache(for presets: [FractalPreset]) {
        for preset in presets.prefix(thumbnailCache.countLimit) {
            guard preset.thumbnailData != nil else { continue }
            _ = preset.thumbnailImage
        }
    }

    /// Stable cache key for a thumbnail payload: a digest of the BYTES, not the
    /// preset id. Scene-card views build display-only presets with a fresh
    /// `UUID()` per body evaluation, so the id-keyed cache missed on every
    /// render — each card re-ran ImageIO decoding and inserted an orphaned
    /// cache entry. Same bytes → same key → cache hit; changed bytes get a new
    /// key, so no explicit invalidation is needed for content changes.
    private static func thumbnailCacheKey(for data: Data) -> NSString {
        var hasher = SHA256()
        hasher.update(data: data)
        let digest = hasher.finalize()
        let hex = digest.prefix(12).map { String(format: "%02x", $0) }.joined()
        return hex as NSString
    }

    var thumbnailImage: PlatformImage? {
        guard let data = thumbnailData else { return nil }
        let cacheKey = Self.thumbnailCacheKey(for: data)
        if let cached = Self.thumbnailCache.object(forKey: cacheKey) {
            return cached
        }
        guard let decoded = Self.downsampledImage(from: data) else {
            return nil
        }
        Self.thumbnailCache.setObject(decoded, forKey: cacheKey, cost: data.count)
        return decoded
    }

    private static func downsampledImage(from data: Data) -> PlatformImage? {
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, options as CFDictionary) else {
            return nil
        }
        let downsampleOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: thumbnailMaxPixelSize,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, downsampleOptions as CFDictionary) else {
            return nil
        }
        #if os(visionOS) || os(iOS)
        return UIImage(cgImage: cgImage)
        #elseif os(macOS)
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        #endif
    }
}

extension FractalPreset {
    var isCustomScenePreset: Bool {
        embeddedFormula != nil
    }

    var hasMusicReactiveMappings: Bool {
        let mappings = audioReactiveConfig?.musicReactiveMappings
            ?? sceneState?.audioReactive.musicReactiveMappings
            ?? musicReactiveMappings
            ?? []
        return !mappings.isEmpty
    }

    /// Whether this preset belongs to the "Jumping Off" (static starting point)
    /// smart view. Classification is a content trait (`jumpingOff`) or the
    /// absence of music mappings — never a hardcoded scene name, and never the
    /// presence of an embedded formula. Smart views are non-exclusive, so a
    /// scene with an embedded DE also appears under Custom Scenes.
    var isJumpingOffPreset: Bool {
        jumpingOff == true || !hasMusicReactiveMappings
    }

    /// Whether this preset should participate in desktop left/right scene
    /// switching. Includes both Jumping Off and Music Reactive presets, while
    /// excluding custom embedded-formula scenes.
    var isKeyboardSwitchableStaticPreset: Bool {
        !isCustomScenePreset
    }
}

// MARK: - Scene file compression

/// Shared by the app and Quick Look. The magic identifies a versioned LZFSE
/// envelope; files without it remain ordinary JSON, regardless of extension.
/// Kept here because this source is compiled into all three targets.
enum SceneFileCodec {
    private static let magic = Data("THRSCN01".utf8)
    private static let headerSize = 48 // magic + decoded length + SHA-256
    static let maximumJSONSize = 64 * 1024 * 1024

    enum FileError: LocalizedError {
        case tooLarge, invalidCompressedFile
        var errorDescription: String? {
            switch self {
            case .tooLarge: return "The scene exceeds the 64 MB file size limit."
            case .invalidCompressedFile: return "The compressed scene is damaged or uses an unsupported format."
            }
        }
    }

    static func isCompressed(_ data: Data) -> Bool {
        data.starts(with: magic)
    }

    static func encode<T: Encodable>(_ value: T, encoder: JSONEncoder) throws -> Data {
        // Indentation makes repeated compatibility fields differ by nesting
        // depth and noticeably worsens LZFSE's output. Keep the full document,
        // but encode it compactly before compression. Copy the configuration:
        // callers also reuse their encoder for human-readable JSON backups.
        let compact = JSONEncoder()
        compact.outputFormatting = encoder.outputFormatting.subtracting(.prettyPrinted)
        compact.dateEncodingStrategy = encoder.dateEncodingStrategy
        compact.dataEncodingStrategy = encoder.dataEncodingStrategy
        compact.keyEncodingStrategy = encoder.keyEncodingStrategy
        compact.nonConformingFloatEncodingStrategy = encoder.nonConformingFloatEncodingStrategy
        compact.userInfo = encoder.userInfo
        return try compressJSON(compact.encode(value))
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data, decoder: JSONDecoder) throws -> T {
        try decoder.decode(type, from: jsonData(from: data))
    }

    static func compressJSON(_ json: Data) throws -> Data {
        guard json.count <= maximumJSONSize else { throw FileError.tooLarge }
        guard !json.isEmpty else { return json }
        let capacity = json.count + json.count / 8 + 1024
        var compressed = Data(count: capacity)
        let count = compressed.withUnsafeMutableBytes { destination in
            json.withUnsafeBytes { source in
                compression_encode_buffer(destination.bindMemory(to: UInt8.self).baseAddress!, capacity,
                    source.bindMemory(to: UInt8.self).baseAddress!, json.count, nil, COMPRESSION_LZFSE)
            }
        }
        // Small or incompressible documents can stay JSON. Detection is by
        // content, so both representations remain interchangeable.
        guard count > 0, count + headerSize < json.count else { return json }
        var result = magic
        let length = UInt64(json.count)
        for shift in stride(from: 56, through: 0, by: -8) {
            result.append(UInt8(truncatingIfNeeded: length >> shift))
        }
        result.append(contentsOf: SHA256.hash(data: json))
        result.append(compressed.prefix(count))
        return result
    }

    static func jsonData(from data: Data) throws -> Data {
        guard data.count <= maximumJSONSize + headerSize else { throw FileError.tooLarge }
        guard isCompressed(data) else {
            // Recognize the envelope family, so future versions fail clearly
            // instead of being mistaken for malformed JSON.
            if data.starts(with: Data("THRSCN".utf8)) { throw FileError.invalidCompressedFile }
            return data
        }
        guard data.count > headerSize else { throw FileError.invalidCompressedFile }
        let length = data.dropFirst(8).prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard length > 0, length <= UInt64(maximumJSONSize) else { throw FileError.tooLarge }
        let expectedSize = Int(length)
        let payload = Data(data.dropFirst(headerSize))
        var json = Data(count: expectedSize)
        let count = json.withUnsafeMutableBytes { destination in
            payload.withUnsafeBytes { source in
                compression_decode_buffer(destination.bindMemory(to: UInt8.self).baseAddress!, expectedSize,
                    source.bindMemory(to: UInt8.self).baseAddress!, payload.count, nil, COMPRESSION_LZFSE)
            }
        }
        guard count == expectedSize,
              Data(SHA256.hash(data: json)) == Data(data.dropFirst(16).prefix(32)) else {
            throw FileError.invalidCompressedFile
        }
        return json
    }
}
