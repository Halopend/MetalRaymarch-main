//
//  FractalPreset.swift
//  Threshold
//
//  Represents a saved preset with all render settings.
//  Extracted from PresetManager.swift for single-responsibility.
//

import SwiftUI
import Foundation
import simd
import CryptoKit
import Compression
import zlib

// MARK: - Canonical scene state

/// Describes why a state snapshot is being restored. A shared scene is allowed
/// to opt into comfort features, but it must not turn off a user's safety bubble.
/// Session/preview restoration, on the other hand, must reproduce the captured
/// state exactly so cancel and relaunch are lossless.
enum SceneRestoreScope: Sendable {
    case scene
    case session
}

/// Both the legacy/custom single warp and the composable transform stack. The
/// former was previously live-only and therefore disappeared on save/reset.
struct SceneSpaceState: Codable, Equatable {
    // Custom space warp (built-in "Twist" by default; a loaded .threshfx warp can
    // override the GPU function). Strength 0 = off (dead-code-eliminated).
    // Built-in Twist origin point (x, y, z). Origin defaults to the world center.
    // Built-in Twist orientation: the axis the twist rotates about (normalized in
    // the shader). Default = vertical (+Y), matching the original Y-axis twist.
    // Composable domain-transform stack (Transformations UI). Order = order of
    // application; empty = off. See SpaceWarpOpValue / TransformationsSection.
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

    init(capturing settings: RenderSettings, immersionStyle: String? = nil, settled: Bool = false) {
        self = settings.captureSceneState(immersionStyle: immersionStyle, settled: settled)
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
        quality = (try? c.decodeIfPresent(SceneQualityState.self, forKey: .quality))
            ?? SceneQualityState(values: .legacyDefaults)
        display = (try? c.decodeIfPresent(SceneDisplayState.self, forKey: .display)) ?? SceneDisplayState()
        safetyBubble = (try? c.decodeIfPresent(SafetyBubbleConfig.self, forKey: .safetyBubble)) ?? SafetyBubbleConfig()
        handAttraction = (try? c.decodeIfPresent(HandAttractionConfig.self, forKey: .handAttraction)) ?? HandAttractionConfig()
        audioReactive = (try? c.decodeIfPresent(AudioReactiveConfig.self, forKey: .audioReactive)) ?? AudioReactiveConfig()
        space = (try? c.decodeIfPresent(SceneSpaceState.self, forKey: .space)) ?? SceneSpaceState()
        // Heal repeat groups split by an interloper op — scene files are external
        // input, and everything downstream (the Transformations editor above all)
        // assumes one groupID names one contiguous run.
        space.warpStack = space.warpStack.normalizingGroupContiguity()
        // A retired Box-Fold Mandelbulb scene is the Mandelbulb plus this step.
        if let limit = geometry.retiredBoxFoldLimit {
            geometry.retiredBoxFoldLimit = nil
            space.warpStack.append(RetiredMandelbulbVariant.boxFoldStep(limit: limit))
        }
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
            let currentRaySteps = mergedQuality.baseMaxRaySteps
            mergedQuality.scene = quality.values
            if scope == .scene {
                mergedQuality.baseMaxRaySteps = QualityPreset.sceneRaySteps(
                    quality.baseMaxRaySteps, current: currentRaySteps, fractalType: geometry.fractalType)
            }
            if includePerformance, let tileSize = quality.tileSize {
                mergedQuality.tileSize = tileSize
            }
            if let strength = quality.coneMarchStrength {
                mergedQuality.coneMarchStrength = ControlCatalog.coneMarchStrength.clamp(strength)
            }
            settings.qualityConfig = mergedQuality
            settings.resolutionScale = preservedResolutionScale

            settings.colorConfig = color
            settings.lightingConfig = lighting

            var mergedDisplay = settings.displayConfig
            mergedDisplay.scene = display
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
/// Vision Pro is opt-in: an explicit `.all` marks a scene as working well on the
/// headset. An absent field means nobody has decided, which hides the scene there.
///
/// Defined here rather than in the app-only `SceneTags.swift` because the Quick
/// Look targets compile `FractalPreset` without the scene-tagging UI.
enum PlatformVisibility: String, Codable, CaseIterable, Sendable {
    /// Every platform, including Vision Pro. Written explicitly, this is the
    /// "available on Vision Pro" mark. Builds that predate the mark already
    /// decode it, which a new case would not allow.
    case all
    /// Flat displays — macOS, iPadOS, iOS. Hidden from visionOS.
    case flat

    /// Older builds also wrote `"mac"` for a Mac-only scene. That distinction is
    /// gone; such a file reads as "not on Vision Pro".
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let value = raw == "mac" ? .flat : PlatformVisibility(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(
                in: container, debugDescription: "Unknown platform visibility \"\(raw)\"")
        }
        self = value
    }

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
            if isReservedTag(tag) { return .flat }
        }
        return nil
    }

    /// The reserved tag this value used to be written as, for one-release
    /// backward-compatible exports. `nil` for `.all`.
    var legacyTag: String? {
        switch self {
        case .all: return nil
        case .flat: return Self.flatLegacyTag
        }
    }

    /// Whether a scene is offered on Vision Pro: only when marked, whether it is
    /// built in, personal or imported.
    static func isAvailableOnVisionPro(_ value: PlatformVisibility?) -> Bool { value == .all }

    /// What a scene created on this device starts with. One made on the headset
    /// is marked, or it would vanish from the library as soon as it is saved.
    static var forNewScene: PlatformVisibility? {
#if os(visionOS)
        .all
#else
        nil
#endif
    }

    /// Whether a document appears on a host. Only Vision Pro excludes
    /// screen-only content, so that flag also selects the opt-in rule.
    static func isVisible(_ value: PlatformVisibility?, includesScreenOnly: Bool) -> Bool {
        includesScreenOnly || isAvailableOnVisionPro(value)
    }
}

extension CodingUserInfoKey {
    /// True on an encoder that writes a session snapshot (the last state, the
    /// Reset target, kept edits) rather than a library file: the scene then
    /// records whether it came from a self-contained file.
    static let sceneSnapshot = CodingUserInfoKey(rawValue: "threshold.sceneSnapshot")!
}

/// Represents a saved preset with all render settings
struct FractalPreset: Codable, Identifiable, Sendable {
    /// 5: a formula or effect may be stored as a reference (no Metal source).
    static let currentSchemaVersion = 5

    let id: UUID
    var name: String
    /// User-authored labels used to build flexible collections in Explore.
    /// Empty for scenes written before tagging was introduced.
    var tags: [String] = []
    /// Platform gate. Optional so files written before the field existed decode
    /// to `nil` (undecided) after the legacy-tag shim runs.
    var platformVisibility: PlatformVisibility?
    /// Folder category this file was last saved into, relative to its kind root
    /// (`["Caverns", "Ice Caves"]`). A portability hint for sharing; the on-disk
    /// folder always wins once the file lives in a store.
    var categoryPath: [String]?
    /// The user's standing choice to keep this scene's own copy of its
    /// formula and effects (`.threshx`) even when the app and the library
    /// manage them all. Off, the scene is stored by content: references only
    /// (`.thresh`) when everything it uses is managed, in full otherwise.
    var embedsEffects: Bool = false
    /// The file this scene was read from is self-contained (`.threshx`), so
    /// its copies are used as they are. Set from the extension; never written
    /// to a library file, where the extension says it. Session snapshots,
    /// which have no file name, write it under their own key
    /// (`CodingUserInfoKey.sceneSnapshot`).
    var fileIsSelfContained: Bool = false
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
    var colorSchemeContrast: Float = ControlCatalog.colorSchemeContrast.defaultValue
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
    // Composable domain-transform stack (Transformations section). Optional for
    // backward compatibility — older files decode to nil and keep live values.
    var spaceWarpOps: [SpaceWarpOpValue]?

    // === MODULAR LIGHTING EFFECTS (v2.0) ===
    // Card-based lighting system with presets
    var spotlightBrightness: Float?
    var lightMotionSpeed: Float?
    var lights: SceneLights?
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
    /// The view this scene opens with on particular device classes, keyed by
    /// `SceneDeviceClass.rawValue`. A class without an entry uses the scene's
    /// own camera. Older builds ignore the field and keep it out of their saves.
    var deviceFraming: [String: SceneDeviceFraming]?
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
    var boundingShapeFogMode: Int?        // Bounding edge treatment: 0=off, 1=Ghost Fade, 2=Inner Shadow
    var boundingShapeShadowDepth: Float?  // Inner Shadow band width, fraction of boundingShapeRadius
    var boundingShapeType: Float?         // Bounding Shape family/preset (sphere/cube/platonic), same encoding as safetyBubbleShape
    var boundToSpaceEnabled: Bool?        // Bound to Space (assumed-room clip) on/off
    /// Flat mirror of `SceneState.quality.coneMarchingEnabled`, so scenes in
    /// the flat format can opt out of cone marching too. nil = not set (on).
    var coneMarchingEnabled: Bool?
    var boundToSpaceMode: Int?            // 0 = Match Space, 1 = Ceiling Open, 2 = Walls Open
    var boundSpaceWidth: Float?           // assumed room width (world x), meters
    var boundSpaceDepth: Float?           // assumed room depth (world z), meters
    var boundSpaceHeight: Float?          // assumed room height (world y), meters
    var boundAmbientStrength: Float?      // room-derived ambient occlusion, 0 = off
    var platformRadius: Float?            // DisplayConfig — glass-floor size
    var cellShadingEnabled: Bool?         // ColorConfig — toon shading on/off
    var cellShadingLevels: Float?         // ColorConfig — toon banding levels
    var aoStrength: Float?                // ColorConfig — ambient-occlusion blend (0 = old flat ambient)
    var tonemapStrength: Float?           // ColorConfig — filmic (ACES) tonemap blend (0 = old plain clamp)
    var lightVariationRate: Float?        // LightingConfig — master time-variation speed
    var beatFlashEffect: BeatFlashEffect?       // LightingConfig — beat-driven flash
    var polarRotationEffect: PolarRotationEffect? // LightingConfig — polar-angle drift
    var juliaDriftEffect: JuliaDriftEffect?       // LightingConfig — Julia-C orbit
    var effectModulators: [EffectModulator]?      // LightingConfig — cycle buttons on effect amounts
    var postFilterLayers: [PostFilterLayer]?      // LightingConfig — Post Processing stack
    var foldSeamEffect: FoldSeamEffect?           // LightingConfig — glowing fold seams
    var safetyBubbleFadeEnabled: Bool?    // SafetyBubbleConfig — edge fade on/off
    var safetyBubbleFadeWidth: Float?     // SafetyBubbleConfig — edge fade width

    enum CodingKeys: String, CodingKey {
        case id, name, tags, platformVisibility, categoryPath, embedsEffects, jumpingOff
        case fileIsSelfContained = "selfContainedSnapshot"
        case createdAt, updatedAt, rating
        case fractalIterations, maxRaySteps, colorMix, colorIterations, position, scale
        case fractalType, colorScheme, colorSchemeSaturation, colorSchemeContrast, colorSchemeGamma
        case colorSchemeVibrance, colorSchemeCurve, colorSchemeShadows, colorSchemeHighlights
        case minDistance, fractalScale, foldingLimit, sphereRadius, formulaParamValues
        case worldRotationX, worldRotationY, worldRotationZ, worldRotationW, detailScale
        case resolutionScale, tileSize, safetyBubbleEnabled, safetyBubbleRadius, safetyBubbleShape, safetyBubbleBlend
        // Space module (domain transforms)
        case sphericalInversionMode, sphericalInversionRadius
        case sphereProjectionEnabled, sphereProjectionBlend, sphereProjectionRadius
        case spaceWarpOps
        // v2.0 modular lighting effects
        case spotlightBrightness
        case lightMotionSpeed
        case lights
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
        case deviceFraming          // per-device-class camera (and optional quality)
        // Additional scene state (previously dropped on save)
        case platformEnabled, platformRadius
        case mixedModeScene, boundingShapeEnabled, boundingShapeRadius
        case boundingShapeFogMode, boundingShapeShadowDepth, boundingShapeType
        case boundToSpaceEnabled, boundToSpaceMode, boundSpaceWidth, boundSpaceDepth, boundSpaceHeight
        case boundAmbientStrength, coneMarchingEnabled
        case cellShadingEnabled, cellShadingLevels, aoStrength, tonemapStrength
        case lightVariationRate, beatFlashEffect, polarRotationEffect, juliaDriftEffect, effectModulators, postFilterLayers, foldSeamEffect
        case safetyBubbleFadeEnabled, safetyBubbleFadeWidth
        case handAttraction
    }
    
    init(id: UUID = UUID(), name: String, createdAt: Date = Date(), updatedAt: Date? = nil) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }

    /// One typed compatibility schema owns flat-field I/O and canonical export
    /// projection and ordinary restore policy. Context-dependent migrations,
    /// comfort policy, shader selection and module precedence remain explicit.
    private struct LegacySceneField: Sendable {
        let decode: @Sendable (inout FractalPreset, KeyedDecodingContainer<CodingKeys>, SceneState?) throws -> Void
        let encode: @Sendable (FractalPreset, inout KeyedEncodingContainer<CodingKeys>) throws -> Void
        let capture: @Sendable (inout FractalPreset, SceneState) -> Void
        let resolve: @Sendable (FractalPreset) -> SceneSettingPatch?

        init<Value: Codable & Sendable>(
            required key: CodingKeys,
            _ path: WritableKeyPath<FractalPreset, Value> & Sendable,
            canonical: KeyPath<SceneState, Value> & Sendable,
            target: (ReferenceWritableKeyPath<RenderSettings, Value> & Sendable)? = nil,
            restoreUsing: (@Sendable (RenderSettings, Value) -> Void)? = nil
        ) {
            decode = { preset, container, state in
                let value = try container.decodeIfPresent(Value.self, forKey: key)
                    ?? state?[keyPath: canonical] ?? preset[keyPath: path]
                preset[keyPath: path] = value
            }
            encode = { preset, container in try container.encode(preset[keyPath: path], forKey: key) }
            capture = { $0[keyPath: path] = $1[keyPath: canonical] }
            resolve = { preset in
                let value = preset[keyPath: path]
                if let restoreUsing { return SceneSettingPatch { restoreUsing($0, value) } }
                return target.map { SceneSettingPatch($0, value: value) }
            }
        }

        init<Value: Codable & Sendable>(
            optional key: CodingKeys,
            _ path: WritableKeyPath<FractalPreset, Value?> & Sendable,
            canonical: (KeyPath<SceneState, Value> & Sendable)? = nil,
            target: (ReferenceWritableKeyPath<RenderSettings, Value> & Sendable)? = nil,
            absent: Value? = nil
        ) {
            decode = { preset, container, _ in
                preset[keyPath: path] = try container.decodeIfPresent(Value.self, forKey: key)
            }
            encode = { preset, container in try container.encodeIfPresent(preset[keyPath: path], forKey: key) }
            capture = { preset, state in
                if let canonical { preset[keyPath: path] = state[keyPath: canonical] }
            }
            resolve = { preset in
                guard let target, let value = preset[keyPath: path] ?? absent else { return nil }
                return SceneSettingPatch(target, value: value)
            }
        }

        init<Value: Codable & Sendable>(
            defaulted key: CodingKeys,
            _ path: WritableKeyPath<FractalPreset, Value?> & Sendable,
            canonical: (KeyPath<SceneState, Value> & Sendable)? = nil,
            fallback: Value,
            inheritCanonical: Bool = true,
            target: (ReferenceWritableKeyPath<RenderSettings, Value> & Sendable)? = nil,
            absent: Value? = nil
        ) {
            decode = { preset, container, state in
                preset[keyPath: path] = try container.decodeIfPresent(Value.self, forKey: key)
                    ?? (inheritCanonical ? canonical.flatMap { state?[keyPath: $0] } : nil) ?? fallback
            }
            encode = { preset, container in try container.encodeIfPresent(preset[keyPath: path], forKey: key) }
            capture = { preset, state in
                if let canonical { preset[keyPath: path] = state[keyPath: canonical] }
            }
            resolve = { preset in
                guard let target, let value = preset[keyPath: path] ?? absent else { return nil }
                return SceneSettingPatch(target, value: value)
            }
        }
    }

    private static let legacySceneFields: [LegacySceneField] = [
        LegacySceneField(required: .fractalIterations, \.fractalIterations, canonical: \SceneState.quality.baseFractalIterations, target: \RenderSettings.baseFractalIterations),
        LegacySceneField(required: .maxRaySteps, \.maxRaySteps, canonical: \SceneState.quality.baseMaxRaySteps, target: \RenderSettings.baseMaxRaySteps),
        LegacySceneField(required: .colorMix, \.colorMix, canonical: \SceneState.color.colorMix, target: \RenderSettings.colorMix),
        LegacySceneField(required: .colorIterations, \.colorIterations, canonical: \SceneState.color.colorIterations, target: \RenderSettings.colorIterations),
        LegacySceneField(required: .position, \.position, canonical: \SceneState.geometry.position, target: \RenderSettings.position),
        LegacySceneField(required: .scale, \.scale, canonical: \SceneState.geometry.scale, target: \RenderSettings.scale),
        LegacySceneField(required: .fractalType, \.fractalType, canonical: \SceneState.geometry.fractalType, target: \RenderSettings.fractalType),
        LegacySceneField(required: .colorScheme, \.colorScheme, canonical: \SceneState.color.colorScheme, restoreUsing: { $0.transitionToColorScheme($1) }),
        LegacySceneField(required: .colorSchemeSaturation, \.colorSchemeSaturation, canonical: \SceneState.color.colorSchemeSaturation, target: \RenderSettings.colorSchemeSaturation),
        LegacySceneField(required: .colorSchemeContrast, \.colorSchemeContrast, canonical: \SceneState.color.colorSchemeContrast, target: \RenderSettings.colorSchemeContrast),
        LegacySceneField(required: .colorSchemeGamma, \.colorSchemeGamma, canonical: \SceneState.color.colorSchemeGamma, target: \RenderSettings.colorSchemeGamma),
        LegacySceneField(defaulted: .colorSchemeVibrance, \.colorSchemeVibrance, canonical: \SceneState.color.colorSchemeVibrance, fallback: 0.8, target: \RenderSettings.colorSchemeVibrance, absent: 0.0),
        LegacySceneField(defaulted: .colorSchemeCurve, \.colorSchemeCurve, canonical: \SceneState.color.colorSchemeCurve, fallback: 0.0, target: \RenderSettings.colorSchemeCurve, absent: 0.0),
        LegacySceneField(defaulted: .colorSchemeShadows, \.colorSchemeShadows, canonical: \SceneState.color.colorSchemeShadows, fallback: -0.018, target: \RenderSettings.colorSchemeShadows, absent: 0.0),
        LegacySceneField(defaulted: .colorSchemeHighlights, \.colorSchemeHighlights, canonical: \SceneState.color.colorSchemeHighlights, fallback: 0.02, target: \RenderSettings.colorSchemeHighlights, absent: 0.0),
        LegacySceneField(required: .minDistance, \.minDistance, canonical: \SceneState.geometry.minDistance, target: \RenderSettings.minDistance),
        LegacySceneField(required: .fractalScale, \.fractalScale, canonical: \SceneState.geometry.fractalScale, target: \RenderSettings.fractalScale),
        LegacySceneField(required: .foldingLimit, \.foldingLimit, canonical: \SceneState.geometry.foldingLimit, target: \RenderSettings.foldingLimit),
        LegacySceneField(required: .sphereRadius, \.sphereRadius, canonical: \SceneState.geometry.sphereRadius, target: \RenderSettings.sphereRadius),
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
        LegacySceneField(optional: .sphericalInversionMode, \.sphericalInversionMode, canonical: \SceneState.display.sphericalInversionMode, target: \RenderSettings.sphericalInversionMode, absent: .off),
        LegacySceneField(optional: .sphericalInversionRadius, \.sphericalInversionRadius, canonical: \SceneState.display.sphericalInversionRadius, target: \RenderSettings.sphericalInversionRadius, absent: 2.0),
        LegacySceneField(optional: .sphereProjectionEnabled, \.sphereProjectionEnabled, canonical: \SceneState.display.sphereProjectionEnabled, target: \RenderSettings.sphereProjectionEnabled, absent: false),
        LegacySceneField(optional: .sphereProjectionBlend, \.sphereProjectionBlend, canonical: \SceneState.display.sphereProjectionBlend, target: \RenderSettings.sphereProjectionBlend, absent: 1.0),
        LegacySceneField(optional: .sphereProjectionRadius, \.sphereProjectionRadius, canonical: \SceneState.display.sphereProjectionRadius, target: \RenderSettings.sphereProjectionRadius, absent: 1.0),
        LegacySceneField(optional: .spotlightBrightness, \.spotlightBrightness, canonical: \SceneState.display.spotlightBrightness, target: \RenderSettings.spotlightBrightness, absent: 1),
        LegacySceneField(optional: .lightMotionSpeed, \.lightMotionSpeed, canonical: \SceneState.display.lightMotionSpeed, target: \RenderSettings.lightMotionSpeed, absent: 1),
        LegacySceneField(optional: .lights, \.lights, canonical: \SceneState.display.lights, target: \RenderSettings.sceneLights, absent: SceneLights()),
        LegacySceneField(optional: .surfaceEffect, \.surfaceEffect, canonical: \SceneState.display.resolvedSurfaceEffect),
        LegacySceneField(optional: .simpleAmbientFill, \.simpleAmbientFill, canonical: \SceneState.display.simpleAmbientFill, target: \RenderSettings.simpleAmbientFill, absent: 0.16),
        LegacySceneField(optional: .lightingMode, \.lightingMode, canonical: \SceneState.display.lightingMode, target: \RenderSettings.lightingMode, absent: .animated),
        LegacySceneField(optional: .lightingPreset, \.lightingPreset, canonical: \SceneState.lighting.lightingPreset, target: \RenderSettings.lightingPreset, absent: .off),
        LegacySceneField(optional: .hueRotationEffect, \.hueRotationEffect, canonical: \SceneState.lighting.hueRotationEffect, target: \RenderSettings.hueRotationEffect, absent: .off),
        LegacySceneField(optional: .pulseEffect, \.pulseEffect, canonical: \SceneState.lighting.pulseEffect, target: \RenderSettings.pulseEffect, absent: .off),
        LegacySceneField(optional: .glowEffect, \.glowEffect, canonical: \SceneState.lighting.glowEffect, target: \RenderSettings.glowEffect, absent: .off),
        LegacySceneField(optional: .bloomEffect, \.bloomEffect, canonical: \SceneState.lighting.bloomEffect, target: \RenderSettings.bloomEffect, absent: .off),
        // The stack first: a scene without one clears the previous scene's
        // layers, then the two single-filter fields below rebuild its primaries.
        LegacySceneField(optional: .postFilterLayers, \.postFilterLayers, canonical: \SceneState.lighting.filterLayers, target: \RenderSettings.filterLayers, absent: []),
        LegacySceneField(optional: .edgeDetectionEffect, \.edgeDetectionEffect, canonical: \SceneState.lighting.edgeDetectionEffect),
        LegacySceneField(optional: .convolutionEffect, \.convolutionEffect, canonical: \SceneState.lighting.convolutionEffect, target: \RenderSettings.convolutionEffect, absent: .off),
        LegacySceneField(optional: .fogEffect, \.fogEffect, canonical: \SceneState.lighting.fogEffect, target: \RenderSettings.fogEffect, absent: .off),
        LegacySceneField(optional: .gradientCycleEffect, \.gradientCycleEffect, canonical: \SceneState.lighting.gradientCycleEffect, target: \RenderSettings.gradientCycleEffect, absent: .off),
        LegacySceneField(optional: .linearRailEffect, \.linearRailEffect, canonical: \SceneState.lighting.linearRailEffect, target: \RenderSettings.linearRailEffect, absent: .off),
        LegacySceneField(optional: .colorSchemeAutoTransition, \.colorSchemeAutoTransition, canonical: \SceneState.color.colorSchemeAutoTransition, target: \RenderSettings.colorSchemeAutoTransition, absent: false),
        LegacySceneField(optional: .colorSchemeAutoInterval, \.colorSchemeAutoInterval, canonical: \SceneState.color.colorSchemeAutoInterval, target: \RenderSettings.colorSchemeAutoInterval, absent: 30.0),
        LegacySceneField(optional: .colorSchemeTransitionDuration, \.colorSchemeTransitionDuration, canonical: \SceneState.color.colorSchemeTransitionDuration, target: \RenderSettings.colorSchemeTransitionDuration, absent: 2.0),
        LegacySceneField(optional: .gradientState, \.gradientState, canonical: \SceneState.color.gradientState, target: \RenderSettings.gradientState, absent: GradientState()),
        LegacySceneField(optional: .lightingSoftness, \.lightingSoftness, canonical: \SceneState.color.lightingSoftness, target: \RenderSettings.lightingSoftness, absent: 0.35),
        LegacySceneField(optional: .platformEnabled, \.platformEnabled, canonical: \SceneState.display.platformEnabled, target: \RenderSettings.platformEnabled, absent: true),
        LegacySceneField(optional: .mixedModeScene, \.mixedModeScene),
        LegacySceneField(optional: .boundingShapeEnabled, \.boundingShapeEnabled, canonical: \SceneState.quality.boundingShapeEnabled),
        LegacySceneField(optional: .boundingShapeRadius, \.boundingShapeRadius, canonical: \SceneState.quality.boundingShapeRadius, target: \RenderSettings.boundingShapeRadius, absent: ControlCatalog.boundingShapeRadius.defaultValue),
        LegacySceneField(optional: .boundingShapeFogMode, \.boundingShapeFogMode, canonical: \SceneState.quality.boundingShapeFogMode),
        LegacySceneField(optional: .boundingShapeShadowDepth, \.boundingShapeShadowDepth, canonical: \SceneState.quality.boundingShapeShadowDepth, target: \RenderSettings.boundingShapeShadowDepth, absent: 0.35),
        LegacySceneField(optional: .boundingShapeType, \.boundingShapeType, canonical: \SceneState.quality.boundingShapeType, target: \RenderSettings.boundingShapeType, absent: 0.0),
        LegacySceneField(optional: .boundToSpaceEnabled, \.boundToSpaceEnabled, canonical: \SceneState.quality.boundToSpaceEnabled, target: \RenderSettings.boundToSpaceEnabled, absent: false),
        // No `absent`: a dual-written file without the key keeps sceneState's value;
        // flat-only files are reset to on in `apply` before this patch runs.
        LegacySceneField(optional: .coneMarchingEnabled, \.coneMarchingEnabled, canonical: \SceneState.quality.coneMarchingEnabled, target: \RenderSettings.coneMarchingEnabled),
        LegacySceneField(optional: .boundToSpaceMode, \.boundToSpaceMode, canonical: \SceneState.quality.boundToSpaceMode, target: \RenderSettings.boundToSpaceMode, absent: 0),
        LegacySceneField(optional: .boundSpaceWidth, \.boundSpaceWidth, canonical: \SceneState.quality.boundSpaceWidth, target: \RenderSettings.boundSpaceWidth, absent: 4.0),
        LegacySceneField(optional: .boundSpaceDepth, \.boundSpaceDepth, canonical: \SceneState.quality.boundSpaceDepth, target: \RenderSettings.boundSpaceDepth, absent: 4.0),
        LegacySceneField(optional: .boundSpaceHeight, \.boundSpaceHeight, canonical: \SceneState.quality.boundSpaceHeight, target: \RenderSettings.boundSpaceHeight, absent: 2.5),
        LegacySceneField(optional: .boundAmbientStrength, \.boundAmbientStrength, canonical: \SceneState.quality.boundAmbientStrength, target: \RenderSettings.boundAmbientStrength, absent: 0.5),
        LegacySceneField(optional: .platformRadius, \.platformRadius, canonical: \SceneState.display.platformRadius, target: \RenderSettings.platformRadius, absent: ControlCatalog.platformRadius.defaultValue),
        LegacySceneField(optional: .cellShadingEnabled, \.cellShadingEnabled, canonical: \SceneState.color.cellShadingEnabled, target: \RenderSettings.cellShadingEnabled, absent: false),
        LegacySceneField(optional: .cellShadingLevels, \.cellShadingLevels, canonical: \SceneState.color.cellShadingLevels, target: \RenderSettings.cellShadingLevels, absent: 4.0),
        LegacySceneField(defaulted: .aoStrength, \.aoStrength, canonical: \SceneState.color.aoStrength, fallback: 0.0, inheritCanonical: false, target: \RenderSettings.aoStrength, absent: 0.0),
        LegacySceneField(defaulted: .tonemapStrength, \.tonemapStrength, canonical: \SceneState.color.tonemapStrength, fallback: 0.0, inheritCanonical: false, target: \RenderSettings.tonemapStrength, absent: 0.0),
        LegacySceneField(optional: .lightVariationRate, \.lightVariationRate, canonical: \SceneState.lighting.lightVariationRate, target: \RenderSettings.lightVariationRate, absent: 0.5),
        LegacySceneField(optional: .beatFlashEffect, \.beatFlashEffect, canonical: \SceneState.lighting.beatFlashEffect, target: \RenderSettings.beatFlashEffect, absent: .off),
        LegacySceneField(optional: .polarRotationEffect, \.polarRotationEffect, canonical: \SceneState.lighting.polarRotationEffect, target: \RenderSettings.polarRotationEffect, absent: .off),
        LegacySceneField(optional: .juliaDriftEffect, \.juliaDriftEffect, canonical: \SceneState.lighting.juliaDriftEffect, target: \RenderSettings.juliaDriftEffect, absent: .off),
        LegacySceneField(optional: .effectModulators, \.effectModulators, canonical: \SceneState.lighting.modulators, target: \RenderSettings.modulators, absent: []),
        LegacySceneField(optional: .foldSeamEffect, \.foldSeamEffect, canonical: \SceneState.lighting.foldSeamEffect, target: \RenderSettings.foldSeamEffect, absent: .off),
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
        let decodedRating = try container.decodeIfPresent(Int.self, forKey: .rating) ?? 0
        self.init(id: decodedID, name: decodedName, createdAt: decodedCreatedAt,
                  updatedAt: decodedUpdatedAt)
        tags = rawTags.filter { !PlatformVisibility.isReservedTag($0) }
        platformVisibility = decodedPlatformVisibility
        categoryPath = decodedCategoryPath
        embedsEffects = try container.decodeIfPresent(Bool.self, forKey: .embedsEffects) ?? false
        fileIsSelfContained = try container.decodeIfPresent(Bool.self, forKey: .fileIsSelfContained) ?? false
        jumpingOff = decodedJumpingOff
        rating = decodedRating
        for field in Self.legacySceneFields {
            try field.decode(&self, container, decodedSceneState)
        }
        // A hidden filter is written as switched off (see `hidesPrimary`); the
        // stack holds what the person set.
        if let layers = postFilterLayers {
            if layers.hidesPrimary(.edgeDetection), let index = layers.primaryIndex(of: .edgeDetection) {
                edgeDetectionEffect = layers[index].edgeDetection
            }
            if layers.hidesPrimary(.convolution), let index = layers.primaryIndex(of: .convolution) {
                convolutionEffect = layers[index].convolution
            }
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

        // Retired Mandelbulb variants in the flat layer: the type decoded to
        // `.mandelbulb`; restore the Julia toggle or the fold step here.
        switch RetiredMandelbulbVariant(peeking: container, forKey: .fractalType) {
        case .julia:
            if var vals = formulaParamValues, vals.count > RetiredMandelbulbVariant.juliaParamIndex {
                vals[RetiredMandelbulbVariant.juliaParamIndex] = 1
                formulaParamValues = vals
            }
        case .boxFold:
            if let vals = formulaParamValues, vals.count > RetiredMandelbulbVariant.boxFoldLimitParamIndex {
                let limit = vals[RetiredMandelbulbVariant.boxFoldLimitParamIndex]
                spaceWarpOps = (spaceWarpOps ?? []) + [RetiredMandelbulbVariant.boxFoldStep(limit: limit)]
            }
            fallthrough
        case nil:
            if var vals = formulaParamValues {
                RetiredMandelbulbVariant.seedJuliaConstantIfUnset(&vals, type: fractalType)
                formulaParamValues = vals
            }
        }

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
            // A reference has no source to check until it is resolved.
            if !formula.isReference { try formula.validate() }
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
        // A damaged entry is dropped on its own; the scene still loads.
        let framing = (try? container.decodeIfPresent([String: LossyDeviceFraming].self, forKey: .deviceFraming))?
            .compactMapValues(\.value)
        deviceFraming = (framing?.isEmpty ?? true) ? nil : framing

        // Additional scene state (previously dropped) — all optional/backward-compatible.
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        for field in Self.legacySceneFields { try field.encode(self, &container) }
        if postFilterLayers?.hidesPrimary(.edgeDetection) == true, var edge = edgeDetectionEffect {
            edge.enabled = false
            try container.encode(edge, forKey: .edgeDetectionEffect)
        }
        if postFilterLayers?.hidesPrimary(.convolution) == true, var convolution = convolutionEffect {
            convolution.enabled = false
            try container.encode(convolution, forKey: .convolutionEffect)
        }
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
        if embedsEffects { try container.encode(true, forKey: .embedsEffects) }
        if fileIsSelfContained, encoder.userInfo[.sceneSnapshot] as? Bool == true {
            try container.encode(true, forKey: .fileIsSelfContained)
        }
        try container.encodeIfPresent(jumpingOff, forKey: .jumpingOff)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(updatedAt, forKey: .updatedAt)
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
        // A built-in primitive is fully described by its selector and sizes,
        // so its distance code is not written: the scene stays a primitive
        // scene instead of carrying a copy of code the app already has.
        let carriesBuiltInPrimitive = fractalType == .constructionPrimitive
            && embeddedFormula?.isBundledConstructionPrimitive == true
        try container.encodeIfPresent(carriesBuiltInPrimitive ? nil : embeddedFormula, forKey: .embeddedFormula)

        // Module layer (typed/keyed params)
        try container.encodeIfPresent(schemaVersion, forKey: .schemaVersion)
        try container.encodeIfPresent(modules, forKey: .modules)
        try container.encodeIfPresent(sceneState, forKey: .sceneState)
        if let deviceFraming, !deviceFraming.isEmpty {
            try container.encode(deviceFraming, forKey: .deviceFraming)
        }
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
    /// - `neonModeEnabled`: Eliminates neon orbit tracking when false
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
        neonModeEnabled: Bool,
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
            guard let rawPower = formulaParamValues?.first else { return nil }
            return FormulaCatalog.specializedMandelbulbPower(fractalType: fractalType, rawPower: rawPower)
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
            neonModeEnabled: colorScheme.isNeonMode,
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

    /// `settled`: see `RenderSettings.captureSceneState`. Pass true for a
    /// snapshot that will be compared with another or used as a reset target.
    static func fromSettings(_ settings: RenderSettings, name: String, id: UUID = UUID(), createdAt: Date = Date(), embeddedFormula: EmbeddedFormula? = nil, settled: Bool = false) -> FractalPreset {
        fromState(SceneState(capturing: settings, settled: settled), name: name, id: id,
                  createdAt: createdAt, embeddedFormula: embeddedFormula)
    }

    /// `canonicalOnly` restores `state` exactly. The flat compatibility fields
    /// otherwise re-set each lighting effect, which marks the preset Custom.
    static func fromState(_ state: SceneState, name: String, id: UUID = UUID(),
                          createdAt: Date = Date(), embeddedFormula: EmbeddedFormula? = nil,
                          canonicalOnly: Bool = false) -> FractalPreset {
        var preset = FractalPreset(id: id, name: name, createdAt: createdAt)
        preset.appliesLegacyFlatFields = !canonicalOnly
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
        let hasFlatLayer = sceneState == nil || appliesLegacyFlatFields
        let flatPatch = hasFlatLayer ? Self.legacySceneFields.compactMap { $0.resolve(self) } : []
        let finalType = hasFlatLayer ? fractalType : (sceneState?.geometry.fractalType ?? fractalType)
        let modulePatch = ModuleRegistry.resolve(modules, for: finalType)
        settings.withSceneReplacement {
            let previousRaySteps = settings.baseMaxRaySteps
            applyWithoutPersistence(
                to: settings,
                includePerformance: includePerformance,
                resetEnvironment: resetEnvironment,
                scope: scope,
                flatPatch: flatPatch,
                modulePatch: modulePatch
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
                                         scope: SceneRestoreScope,
                                         flatPatch: [SceneSettingPatch],
                                         modulePatch: [SceneSettingPatch]) {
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
            // an older scene cannot inherit objects, motion or warps from the scene
            // immediately before it.
            settings.scenePrimitives = []
            settings.primitiveRepeats = []
            settings.spaceWarpStrength = 0.0
            settings.spaceWarpOrigin = .zero
            settings.spaceWarpAxis = SIMD3<Float>(0, 1, 0)
            settings.infiniteZoomEnabled = false
            settings.infiniteZoomRate = 0.15
            settings.lightingPlay = false
            settings.shadowsEnabled = true
            settings.zoomFogCompensationEnabled = false
            settings.coneMarchingEnabled = true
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
            for edit in modulePatch { edit.apply(settings) }
            return
        }

        // Schema order preserves type selection before color/geometry writes,
        // lighting preset selection before effects, and gradient after palette.
        // A missing optional with an `absent` policy resets to its authored
        // default; fields without that policy remain destination-owned.
        for edit in flatPatch { edit.apply(settings) }

        settings.targetFractalScale = fractalScale
        
        // Restore formula params for all types (unified path). AUTHORITATIVE:
        // a scene without values means the type's defaults — never the previous
        // scene's parameters.
        settings.formulaParams = fractalType.savedFormulaParams(formulaParamValues)
        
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

        // Composable domain-transform stack (Transformations section). A scene fully
        // defines its transforms, so apply AUTHORITATIVELY: nil/absent (an empty stack
        // or an older pre-transform scene) clears any transforms the previous scene
        // left live, instead of leaking them into this one.
        settings.spaceWarpStack = spaceWarpOps ?? []

        // Bounding Shape (sphere) — a scene's explicit setting wins; otherwise
        // bounding follows the Mixed-immersion rule: scenes marked Mixed are
        // bounded, everything else is unbounded. (The user can still flip the
        // toggle live afterward — this only sets the state at scene load.)
        if let boundingShapeEnabled = boundingShapeEnabled {
            settings.boundingSphereSkipEnabled = boundingShapeEnabled
        } else {
            settings.boundingSphereSkipEnabled = (mixedModeScene == true)
        }
        settings.boundingShapeFogMode = boundingShapeFogMode ?? 0
        // Scene-driven immersion (visionOS). Only the explicit Mixed marker may
        // override the user's sticky presentation preference. Exact session
        // restores (last state / preview rollback) never change presentation.
        if scope == .scene {
            applyPresentationIntent()
        }

        // Pre-field scene files could still select the dedicated Edge Detection
        // lighting preset. Preserve that authored outline; other missing fields
        // remain authoritatively OFF so the previous scene cannot leak through.
        settings.edgeDetectionEffect = edgeDetectionEffect
            ?? (lightingPreset ?? .off).effects().edge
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
        for edit in modulePatch { edit.apply(settings) }
    }

    private func applyPresentationIntent() {
        #if os(visionOS)
        Task { @MainActor in
            guard let app = AppModel.shared else { return }
            app.applySceneImmersionPreference(isMixedScene: mixedModeScene == true)
        }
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

// MARK: - Per-device framing

/// Device classes a scene can keep its own view for. Stored by raw value, so
/// an entry for a class a newer build adds survives a save from this one.
enum SceneDeviceClass: String, Codable, CaseIterable, Sendable {
    case mac
    case iPad
    case iPhone
    case visionPro

    /// Product names, so not translated.
    var displayName: String {
        switch self {
        case .mac: return "Mac"
        case .iPad: return "iPad"
        case .iPhone: return "iPhone"
        case .visionPro: return "Vision Pro"
        }
    }
}

/// The view a scene opens with on one device class: camera position, world
/// rotation, base scale and zoom. `quality`, when set, also keeps that class's
/// quality level; when nil the class uses the scene's own quality.
struct SceneDeviceFraming: Codable, Equatable, Sendable {
    var position: SIMD3<Float>
    var scale: Float
    /// World rotation quaternion as (x, y, z, w).
    var rotation: SIMD4<Float>
    var detailScale: Float
    var quality: SceneDeviceQuality?

    init(position: SIMD3<Float>, scale: Float, worldRotation: simd_quatf,
         detailScale: Float, quality: SceneDeviceQuality? = nil) {
        self.position = position
        self.scale = scale
        self.rotation = worldRotation.vector
        self.detailScale = detailScale
        self.quality = quality
    }

    var worldRotation: simd_quatf {
        let q = simd_quatf(vector: rotation)
        return q.length > 1e-6 ? q.normalized : simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    }

    /// Scene files are external input: reject values the renderer cannot use.
    var isUsable: Bool {
        position.x.isFinite && position.y.isFinite && position.z.isFinite
            && scale.isFinite && scale > 0
            && detailScale.isFinite && detailScale > 0
            && rotation.x.isFinite && rotation.y.isFinite && rotation.z.isFinite && rotation.w.isFinite
    }

    /// Same view within float noise, so re-saving an unchanged view writes nothing new.
    func matches(_ other: SceneDeviceFraming) -> Bool {
        func near(_ a: Float, _ b: Float) -> Bool { abs(a - b) <= 1e-4 * max(1, abs(a), abs(b)) }
        let sameRotation = abs(simd_dot(worldRotation.vector, other.worldRotation.vector)) >= 1 - 1e-6
        return near(position.x, other.position.x) && near(position.y, other.position.y)
            && near(position.z, other.position.z) && near(scale, other.scale)
            && near(detailScale, other.detailScale) && sameRotation && quality == other.quality
    }
}

/// A quality level kept for one device class: the same pair the Low…Ultra
/// presets set.
struct SceneDeviceQuality: Codable, Equatable, Sendable {
    var fractalIterations: Int
    var maxRaySteps: Int
}

private struct LossyDeviceFraming: Decodable {
    let value: SceneDeviceFraming?
    init(from decoder: Decoder) throws {
        value = (try? SceneDeviceFraming(from: decoder)).flatMap { $0.isUsable ? $0 : nil }
    }
}

extension SceneDeviceFraming {
    /// Nearest of the 24 axis-aligned orientations, or `rotation` itself when
    /// it sits too evenly between them to pick one.
    static func nearestAxisAlignedRotation(_ rotation: simd_quatf) -> simd_quatf {
        let source = simd_float3x3(rotation.normalized)
        var snapped = simd_float3x3(0)
        var freeColumns = [0, 1, 2], freeRows = [0, 1, 2]
        while !freeColumns.isEmpty {
            var best = (column: freeColumns[0], row: freeRows[0])
            for column in freeColumns {
                for row in freeRows where abs(source[column][row]) > abs(source[best.column][best.row]) {
                    best = (column, row)
                }
            }
            snapped[best.column][best.row] = source[best.column][best.row] < 0 ? -1 : 1
            freeColumns.removeAll { $0 == best.column }
            freeRows.removeAll { $0 == best.row }
        }
        guard simd_determinant(snapped) > 0 else { return rotation }
        let result = simd_quatf(snapped)
        // Same hemisphere as the input, so a slerp between them is the short way.
        return simd_dot(result.vector, rotation.vector) < 0 ? simd_quatf(vector: -result.vector) : result
    }

    /// This view squared to the shape's nearest axis. With `centring`, the
    /// shape's origin also moves onto the view axis of the fixed camera;
    /// depth and zoom are kept.
    func snappedToAxis(centring: Bool) -> SceneDeviceFraming {
        var snapped = self
        snapped.rotation = Self.nearestAxisAlignedRotation(worldRotation).vector
        if centring {
            snapped.position.x = 0
            snapped.position.y = 0
        }
        return snapped
    }
}

extension FractalPreset {
    /// The scene with its camera, and each device's own view, squared to the
    /// shape's nearest axis and centred. A Vision Pro view is only squared:
    /// there the eye is the viewer's head, not a fixed camera.
    func snappingCameraToAxis() -> FractalPreset {
        var preset = self
        preset.applyFraming(ownFraming(includingQuality: false).snappedToAxis(centring: true))
        for device in framedDeviceClasses {
            preset.setFraming(framing(for: device)?.snappedToAxis(centring: device != .visionPro), for: device)
        }
        return preset
    }

    func framing(for device: SceneDeviceClass) -> SceneDeviceFraming? {
        deviceFraming?[device.rawValue]
    }

    /// Classes this build knows that have their own view, in display order.
    var framedDeviceClasses: [SceneDeviceClass] {
        SceneDeviceClass.allCases.filter { framing(for: $0) != nil }
    }

    mutating func setFraming(_ framing: SceneDeviceFraming?, for device: SceneDeviceClass) {
        var all = deviceFraming ?? [:]
        all[device.rawValue] = framing
        deviceFraming = all.isEmpty ? nil : all
    }

    /// The view this preset itself opens with, read from whichever layer
    /// `apply` lets win.
    func ownFraming(includingQuality: Bool) -> SceneDeviceFraming {
        if let state = sceneState, !appliesLegacyFlatFields {
            let g = state.geometry
            return SceneDeviceFraming(
                position: g.position, scale: g.scale, worldRotation: g.worldRotation,
                detailScale: g.detailScale,
                quality: includingQuality
                    ? SceneDeviceQuality(fractalIterations: state.quality.baseFractalIterations,
                                         maxRaySteps: state.quality.baseMaxRaySteps)
                    : nil)
        }
        let rotation: simd_quatf
        if let x = worldRotationX, let y = worldRotationY, let z = worldRotationZ, let w = worldRotationW {
            rotation = simd_quatf(ix: x, iy: y, iz: z, r: w)
        } else {
            rotation = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        }
        return SceneDeviceFraming(
            position: position, scale: scale, worldRotation: rotation,
            detailScale: detailScale ?? 1.0,
            quality: includingQuality
                ? SceneDeviceQuality(fractalIterations: fractalIterations, maxRaySteps: maxRaySteps)
                : nil)
    }

    /// Writes a view into both the canonical state and the legacy fields, so
    /// either apply path opens with it. Quality is written only if the view has one.
    mutating func applyFraming(_ framing: SceneDeviceFraming) {
        let rotation = framing.worldRotation
        position = framing.position
        scale = framing.scale
        worldRotationX = rotation.imag.x
        worldRotationY = rotation.imag.y
        worldRotationZ = rotation.imag.z
        worldRotationW = rotation.real
        detailScale = framing.detailScale
        sceneState?.geometry.position = framing.position
        sceneState?.geometry.scale = framing.scale
        sceneState?.geometry.worldRotation = rotation
        sceneState?.geometry.detailScale = framing.detailScale
        if let quality = framing.quality {
            fractalIterations = quality.fractalIterations
            maxRaySteps = quality.maxRaySteps
            sceneState?.quality.baseFractalIterations = quality.fractalIterations
            sceneState?.quality.baseMaxRaySteps = quality.maxRaySteps
        }
    }

    /// The scene as `device` shows it: its own view when it has one. Applying
    /// it twice changes nothing.
    func resolved(for device: SceneDeviceClass) -> FractalPreset {
        guard let framing = framing(for: device) else { return self }
        var preset = self
        preset.applyFraming(framing)
        return preset
    }

    /// Lives here, not in PendingSceneEdits.swift, because `storing(_:from:)`
    /// uses it and the Quick Look targets compile this file alone.
    ///
    /// This scene's content with `original`'s name and library details, for
    /// saving edits made to `original`. Edited snapshots are made with the
    /// scene's own id (`fromSettings(id:)`), so the identity already matches.
    /// Per-device views are not carried: a snapshot is already in one device's
    /// view, so loading it must not apply a device view again. To save a
    /// snapshot over a stored scene, use `storing(_:from:)`, which keeps them.
    func carryingMetadata(from original: FractalPreset) -> FractalPreset {
        var preset = self
        preset.name = original.name
        preset.createdAt = original.createdAt
        preset.tags = original.tags
        preset.platformVisibility = original.platformVisibility
        preset.categoryPath = original.categoryPath
        preset.embedsEffects = original.embedsEffects
        preset.fileIsSelfContained = original.fileIsSelfContained
        preset.jumpingOff = original.jumpingOff
        preset.rating = original.rating
        preset.mixedModeScene = original.mixedModeScene
        return preset
    }

    /// What to store when `captured`, a snapshot of this scene as shown on
    /// `device`, is saved over this stored scene. If the device has its own
    /// view, the captured camera (and quality, if the view keeps one) updates
    /// that view and the scene's shared camera is kept. Otherwise the capture
    /// replaces the shared camera, as before.
    func storing(_ captured: FractalPreset, from device: SceneDeviceClass) -> FractalPreset {
        var stored = captured.carryingMetadata(from: self)
        stored.deviceFraming = deviceFraming
        guard let kept = framing(for: device) else { return stored }
        let keepsQuality = kept.quality != nil
        let shown = captured.ownFraming(includingQuality: keepsQuality)
        stored.setFraming(shown.matches(kept) ? kept : shown, for: device)
        stored.applyFraming(ownFraming(includingQuality: keepsQuality))
        return stored
    }
}

// MARK: - Scene file compression

/// Shared by the app and Quick Look. Compressed scenes are ordinary gzip
/// (RFC 1952) around the JSON document, so `gunzip`, Python's `gzip` module or
/// any zlib binding reads them without knowing anything about this app. Files
/// are recognised by content, never by extension: gzip, plain JSON, and the
/// earlier private `THRSCN01` LZFSE envelope (read-only) all decode.
/// Kept here because this source is compiled into all three targets, which
/// is also why it uses only system libraries (Compression and zlib).
enum SceneFileCodec {
    private static let gzipMagic = Data([0x1f, 0x8b, 0x08])
    private static let gzipOverhead = 18 // 10-byte header + CRC-32 + length
    private static let legacyMagic = Data("THRSCN01".utf8)
    private static let legacyHeaderSize = 48 // magic + decoded length + SHA-256
    static let maximumJSONSize = 64 * 1024 * 1024
    /// Largest file a reader should accept. Gzip from other tools can exceed
    /// its JSON (stored blocks add 5 bytes per 64 KiB, plus optional header
    /// fields), so this leaves slack; the decoded size is capped separately.
    static let maximumFileSize = maximumJSONSize + 1024 * 1024

    enum FileError: LocalizedError {
        case tooLarge, invalidCompressedFile
        var errorDescription: String? {
            switch self {
            case .tooLarge: return String(localized: "The scene exceeds the 64 MB file size limit.")
            case .invalidCompressedFile: return String(localized: "The compressed scene is damaged or uses an unsupported format.")
            }
        }
    }

    /// True for the standard gzip representation written by this codec.
    static func isGzip(_ data: Data) -> Bool {
        data.starts(with: gzipMagic)
    }

    /// True for any compressed representation this codec reads.
    static func isCompressed(_ data: Data) -> Bool {
        isGzip(data) || data.starts(with: legacyMagic)
    }

    static func encode<T: Encodable>(_ value: T, encoder: JSONEncoder) throws -> Data {
        // Indentation only adds bytes for the compressor to remove again. Keep
        // the full document, but encode it compactly before compression. Copy
        // the configuration: callers also reuse their encoder for
        // human-readable JSON backups.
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
        var deflated = Data(count: capacity)
        // COMPRESSION_ZLIB is a raw DEFLATE stream (RFC 1951), which is
        // exactly the body a gzip member carries.
        let count = deflated.withUnsafeMutableBytes { destination in
            json.withUnsafeBytes { source in
                compression_encode_buffer(destination.bindMemory(to: UInt8.self).baseAddress!, capacity,
                    source.bindMemory(to: UInt8.self).baseAddress!, json.count, nil, COMPRESSION_ZLIB)
            }
        }
        // Small or incompressible documents can stay JSON. Detection is by
        // content, so both representations remain interchangeable.
        guard count > 0, count + gzipOverhead < json.count else { return json }
        // Deflate, no flags, no timestamp (identical input gives identical
        // bytes), no extra flags, OS unknown.
        var result = Data([0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xff])
        result.append(deflated.prefix(count))
        appendLittleEndian(crc32(json), to: &result)
        appendLittleEndian(UInt32(truncatingIfNeeded: json.count), to: &result)
        return result
    }

    static func jsonData(from data: Data) throws -> Data {
        guard data.count <= maximumFileSize else { throw FileError.tooLarge }
        if isGzip(data) { return try gunzip(data) }
        if data.starts(with: legacyMagic) { return try legacyJSONData(from: data) }
        // Recognize the legacy envelope family, so unknown versions fail
        // clearly instead of being mistaken for malformed JSON.
        if data.starts(with: Data("THRSCN".utf8)) { throw FileError.invalidCompressedFile }
        return data
    }

    // MARK: gzip (RFC 1952)

    /// Decodes a gzip file with the system zlib, which parses every header
    /// field and verifies each member's CRC-32 and length. Accepts several
    /// members (RFC 1952 section 2.2) and trailing zero padding, as gzip and
    /// Python's gzip module do; any other trailing bytes are rejected. Output
    /// is capped as it is produced, never trusting the declared length.
    private static func gunzip(_ data: Data) throws -> Data {
        var stream = z_stream()
        // 15 + 16: maximum window, gzip wrapper only.
        guard inflateInit2_(&stream, 15 + 16, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw FileError.invalidCompressedFile
        }
        defer { inflateEnd(&stream) }
        var output = Data()
        let chunkSize = 64 * 1024
        var chunk = [UInt8](repeating: 0, count: chunkSize)
        try data.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
            stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(input.count)
            try chunk.withUnsafeMutableBufferPointer { buffer in
                while true {
                    stream.next_out = buffer.baseAddress
                    stream.avail_out = uInt(chunkSize)
                    let status = inflate(&stream, Z_NO_FLUSH)
                    let produced = chunkSize - Int(stream.avail_out)
                    guard output.count + produced <= maximumJSONSize else { throw FileError.tooLarge }
                    output.append(buffer.baseAddress!, count: produced)
                    switch status {
                    case Z_OK:
                        continue
                    case Z_STREAM_END:
                        let rest = UnsafeRawBufferPointer(start: stream.next_in, count: Int(stream.avail_in))
                        if rest.isEmpty || rest.allSatisfy({ $0 == 0 }) { return }
                        guard rest.starts(with: gzipMagic), inflateReset(&stream) == Z_OK else {
                            throw FileError.invalidCompressedFile
                        }
                    default:
                        // Z_BUF_ERROR: truncated. Z_DATA_ERROR: bad header,
                        // data, CRC or length. Z_MEM_ERROR: out of memory.
                        throw FileError.invalidCompressedFile
                    }
                }
            }
        }
        guard !output.isEmpty else { throw FileError.invalidCompressedFile }
        return output
    }

    private static func appendLittleEndian(_ value: UInt32, to data: inout Data) {
        for shift in stride(from: 0, to: 32, by: 8) {
            data.append(UInt8(truncatingIfNeeded: value >> UInt32(shift)))
        }
    }

    /// CRC-32 as used by gzip, zip and PNG (the system zlib's).
    static func crc32<Bytes: DataProtocol>(_ data: Bytes) -> UInt32 {
        var crc = zlib.crc32(0, nil, 0)
        for region in data.regions {
            region.withUnsafeBytes { buffer in
                crc = zlib.crc32(crc, buffer.bindMemory(to: Bytef.self).baseAddress, uInt(buffer.count))
            }
        }
        return UInt32(crc)
    }

    // MARK: Legacy THRSCN01 envelope (read-only)

    /// `THRSCN01`, the decoded length (8 bytes, big endian), a SHA-256 of the
    /// JSON, then an LZFSE payload. No longer written.
    private static func legacyJSONData(from data: Data) throws -> Data {
        guard data.count > legacyHeaderSize else { throw FileError.invalidCompressedFile }
        let length = data.dropFirst(8).prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard length > 0, length <= UInt64(maximumJSONSize) else { throw FileError.tooLarge }
        let expectedSize = Int(length)
        let payload = Data(data.dropFirst(legacyHeaderSize))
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
