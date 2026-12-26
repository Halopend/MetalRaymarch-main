//
//  QualityConfig.swift
//  Threshold
//
//  Domain config: iteration counts, ray steps, and
//  sphere-tracing refinement parameters.
//  Part of the RenderSettings decomposition (Phase 1).
//

import Foundation

/// Bounding-edge treatment shown by the Shape → Bounding tab's picker.
/// Backed by `QualityConfig.boundingShapeFogMode`'s raw Int.
enum BoundingFogMode: Int, CaseIterable, Identifiable, Sendable {
    case off = 0
    case ghostFade = 1
    case innerShadow = 2

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .off: return String(localized: "Off")
        case .ghostFade: return String(localized: "Ghost Fade")
        case .innerShadow: return String(localized: "Inner Shadow")
        }
    }

    var help: String {
        switch self {
        case .off:
            return String(localized: "Hard clip at the bounding shape's edge.")
        case .ghostFade:
            return String(localized: "Fades the fractal out near the bounding shape's edge. In Partial/Mixed immersion the fade goes translucent, revealing passthrough.")
        case .innerShadow:
            return String(localized: "Darkens the fractal near the bounding shape's edge without ever going translucent — stays fully opaque, even in Partial/Mixed immersion. Depth slider controls how far the darkening reaches in.")
        }
    }
}

/// Which faces of the authored space bound the fractal (Shape → Bounding tab's
/// Bound to Space picker). Backed by `QualityConfig.boundToSpaceMode`'s raw Int.
enum BoundToSpaceMode: Int, CaseIterable, Identifiable, Sendable {
    case matchSpace = 0
    case ceilingOpen = 1
    case wallsOpen = 2

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .matchSpace: return String(localized: "Match Space")
        case .ceilingOpen: return String(localized: "Ceiling Open")
        case .wallsOpen: return String(localized: "Walls Open")
        }
    }

    var help: String {
        switch self {
        case .matchSpace:
            return String(localized: "Closed box: the fractal only renders inside the authored space — walls, floor, and ceiling.")
        case .ceilingOpen:
            return String(localized: "Walls and floor bound the fractal; it can extend upward past the ceiling.")
        case .wallsOpen:
            return String(localized: "Only the floor and ceiling bound the fractal; it can extend outward past the walls.")
        }
    }
}

/// User-facing render-detail budgets. The iPhone tiers are derived from the
/// platform ceiling so changing the device's maximum shifts every tier with it.
enum DetailBudgetPreset: String, CaseIterable, Identifiable, Sendable {
    case minimum
    case veryLow
    case low
    case medium
    case high
    case full

    var id: String { rawValue }

    static var visiblePresets: [DetailBudgetPreset] {
        #if os(iOS)
        [.minimum, .veryLow, .low, .medium, .high, .full]
        #else
        [.low, .medium, .high, .full]
        #endif
    }

    var title: String {
        switch self {
        case .minimum: String(localized: "Minimum")
        case .veryLow: String(localized: "Very Low")
        case .low: String(localized: "Low")
        case .medium: String(localized: "Medium")
        case .high: String(localized: "High")
        case .full: String(localized: "Full")
        }
    }

    var icon: String {
        switch self {
        case .minimum: "circle"
        case .veryLow, .low: "circle.grid.2x2"
        case .medium: "circle.grid.3x3"
        case .high: "circle.grid.3x3.fill"
        case .full: "circle.grid.3x3.circle.fill"
        }
    }

    var scale: Float {
        let ceiling = QualityConfig.maximumResolutionScale
        switch self {
        case .minimum: return QualityConfig.minimumResolutionScale
        case .veryLow: return ceiling * 0.4
        case .low: return QualityConfig.lowPresetResolutionScale
        case .medium:
            #if os(iOS)
            return ceiling * (2.0 / 3.0)
            #else
            return 0.50
            #endif
        case .high:
            #if os(iOS)
            return ceiling * (5.0 / 6.0)
            #else
            return 0.75
            #endif
        case .full: return ceiling
        }
    }
}

// SceneQualityTarget (the per-scene "aim for this render quality" hint) was
// removed with the rest of the per-scene performance profile: a scene-level
// quality override created a silent disparity between curated scenes and
// user-authored ones. Every scene renders through the device's own settings.

@dynamicMemberLookup
struct QualityConfig: Codable, Equatable, Sendable {
    /// Fresh-install input scale. The Mac starts at 50%: with Temporal
    /// anti-aliasing that had the lowest error for its GPU time (Dec 2026,
    /// against a 4x supersampled frame), and at 33% near-horizontal edges
    /// stepped while the camera turned. The iOS renderer allows a smaller
    /// budget and starts at 25%.
    static var defaultResolutionScale: Float {
        #if os(iOS)
        0.25
        #else
        0.50
        #endif
    }

    /// The low-detail preset's input scale (the fresh-install scale before
    /// the Mac moved to 50%).
    static var lowPresetResolutionScale: Float {
        #if os(iOS)
        0.25
        #else
        0.33
        #endif
    }

    /// iOS can trade more sharpness for a smaller raymarch workload. Below
    /// MetalFX's supported input sizes, the viewport uses a basic upscale.
    static var minimumResolutionScale: Float {
        #if os(iOS)
        0.10
        #else
        0.33
        #endif
    }

    /// Maximum detail budget for this platform. The iPhone renderer caps its
    /// render input at half-size; other platforms retain their full-resolution top.
    static var maximumResolutionScale: Float {
        #if os(iOS)
        0.50
        #else
        1.0
        #endif
    }

    static var halfResolutionScale: Float { maximumResolutionScale / 2 }

    /// Snap within two displayed percentage points of half the platform budget.
    static func snapResolutionDrag(_ scale: Float) -> Float {
        (48...52).contains(displayedResolutionPercent(scale)) ? halfResolutionScale : scale
    }

    /// Display resolution as a percentage of the platform's available budget.
    /// On iPhone a 0.50 render scale is the full 100% detail budget.
    static func displayedResolutionPercent(_ scale: Float) -> Int {
        guard scale.isFinite, maximumResolutionScale > 0 else { return 0 }
        let relativeScale = min(1, max(0, scale / maximumResolutionScale))
        return Int((relativeScale * 100).rounded())
    }

    /// First-launch DE iteration / ray-step budgets. They match the user-facing
    /// Low quality preset (`QualityPreset.low`) so a fresh install opens at Low,
    /// with the Low preset chip highlighted in the UI. Kept here so
    /// RenderSettings' live defaults, the Codable fallbacks, and the
    /// ControlCatalog slider defaults all agree.
    static let defaultFractalIterations = QualityPreset.low.fractalIterations
    static let defaultMaxRaySteps = QualityPreset.low.raySteps

    /// Default cone-marching strength for the opening scene on a fresh install.
    /// Kept in one place so RenderSettings, Codable migration, and UI reset agree.
    static let defaultConeMarchStrength: Float = 0.84

    /// Upper end of the Cone Marching control. Values above 1 intentionally
    /// extend the footprint beyond the former 100% ceiling for aggressive
    /// performance/quality evaluation.
    static let maximumConeMarchStrength: Float = 2.0

    /// visionOS compositor render-quality ceiling. Single source of truth for both
    /// `configuration.maxRenderQuality` (set at layer creation — governs drawable
    /// texture memory) and the Render Quality slider's top. 0.7 keeps the compositor
    /// drawable below the native-memory cliff while staying visually near-native.
    /// It follows Apple's "set max to the minimum your content needs" guidance:
    /// trimming drawable memory vs 1.0 is more important than exposing an unsafe
    /// top-end setting.
    static let visionMaxRenderQuality: Float = 1.0

    /// visionOS HDR display output (EDR parity with the Mac/iOS grading
    /// overhaul). When true the compositor layer requests `rgba16Float` color —
    /// the compositor's HDR-renderable format, composited as extended linear
    /// Display P3 — so glow/bloom/specular energy above SDR white survives to
    /// the panel instead of clipping at 1.0. The shader already returns
    /// linear-light values (the 8-bit sRGB drawable merely hardware-encoded
    /// them), so the SDR body of the image is unchanged. Costs 2x color-target
    /// bandwidth/memory vs bgra8; flip to false to A/B that against the
    /// adaptive governor.
    static let visionHDRColorEnabled = true

    /// EDR headroom Vision Pro exposes for float-format compositor layers, in
    /// SDR-white units (WWDC23 10089: "xrOS supports an EDR headroom of 2.0").
    /// CompositorServices has no per-frame headroom query (unlike
    /// NSScreen/UIScreen on Mac/iOS), so this is a platform constant stamped
    /// into `ColorSchemeParams.edrHeadroom` whenever the layer is rgba16Float.
    static let visionEDRHeadroom: Float = 2.0

    /// Lowest compositor Render Quality the slider / adaptive governor may reach.
    /// Below the old 0.1 floor so the FPS-holding governor (and manual probing) can
    /// trade more sharpness for headroom on heavy scenes.
    static let visionMinRenderQuality: Float = 0.2

    /// Lowest Render Quality Auto Quality may choose. Higher than the manual
    /// floor: below 40% the image turns to mush faster than the frame rate
    /// improves, and with Auto Upscaling on, the Upscaling stops are spent first.
    static let visionAutoMinRenderQuality: Float = 0.4

    /// First-launch compositor Render Quality on Vision Pro. Auto Quality is
    /// off by default, so this is the quality actually rendered; the 50%
    /// upscale default (`visionDefaultUpscaleScale`) pays for it.
    static let visionDefaultRenderQuality: Float = 0.8

    /// First-launch Auto Quality (the FPS-holding render-quality governor).
    static let defaultAdaptiveRenderQualityEnabled = false

    /// First-launch Auto Upscaling (the Upscaling gearbox that works under
    /// Auto Quality; see `AutoUpscaleController`).
    static let defaultAdaptiveUpscaleEnabled = false

    /// First-launch Smart Advance: on for every platform. A saved choice
    /// (including turning it off) still wins over this default.
    static let defaultSmartAdvanceEnabled = true

    /// Sanitizes values before they cross into CompositorServices. Passing NaN
    /// or infinity to `LayerRenderer.RenderQuality` is a client-contract
    /// violation that can terminate the immersive renderer rather than merely
    /// producing a bad frame.
    static func clampedVisionRenderQuality(
        _ value: Float,
        fallback: Float = visionDefaultRenderQuality
    ) -> Float {
        let safeFallback = fallback.isFinite
            ? min(visionMaxRenderQuality, max(visionMinRenderQuality, fallback))
            : visionDefaultRenderQuality
        guard value.isFinite else { return safeFallback }
        return min(visionMaxRenderQuality, max(visionMinRenderQuality, value))
    }

    /// visionOS foveated spatial upscale: the scene is raymarched at this
    /// fraction of the foveated drawable region per axis and reconstructed to
    /// full size. 1.0 = off (the direct path).
    static let visionUpscaleScaleOff: Float = 1.0
    static let visionUpscaleScale75: Float = 0.75
    static let visionUpscaleScale67: Float = 0.67
    static let visionUpscaleScale50: Float = 0.5
    static let visionUpscaleScale40: Float = 0.4
    static let visionUpscaleScale33: Float = 0.33
    /// The choices the Upscaling control offers, sharpest first.
    static let visionUpscaleScaleOptions: [Float] = [
        visionUpscaleScaleOff, visionUpscaleScale75, visionUpscaleScale67, visionUpscaleScale50,
        visionUpscaleScale40, visionUpscaleScale33,
    ]
    static let visionMinUpscaleScale: Float = visionUpscaleScale33
    /// Peripheral Detail: the share of rays per axis kept at the edge of
    /// vision, on top of the compositor's own foveation. Full = no extra
    /// falloff. Applies while Upscaling is on; see FoveatedPeriphery.swift.
    static let visionPeripheralDetailFull: Float = 1.0
    static let visionPeripheralDetailReduced: Float = 0.5
    static let visionPeripheralDetailLow: Float = 0.33
    static let visionPeripheralDetailOptions: [Float] = [
        visionPeripheralDetailFull, visionPeripheralDetailReduced, visionPeripheralDetailLow,
    ]
    static func nearestVisionPeripheralDetailOption(_ value: Float) -> Float {
        guard value.isFinite else { return visionPeripheralDetailFull }
        return visionPeripheralDetailOptions.min { abs($0 - value) < abs($1 - value) } ?? visionPeripheralDetailFull
    }

    /// First-launch Upscaling on Vision Pro.
    static let visionDefaultUpscaleScale: Float = visionUpscaleScale50

    /// Non-finite values turn the upscale off rather than reaching the size
    /// maths, where rounding a NaN to an integer traps.
    static func clampedVisionUpscaleScale(_ value: Float) -> Float {
        guard value.isFinite else { return visionUpscaleScaleOff }
        return min(visionUpscaleScaleOff, max(visionMinUpscaleScale, value))
    }

    /// The option closest to `value`. The stored setting is always one of the
    /// options: every write and decode goes through here, so the picker (which
    /// shows options) and the renderer (which compares the number against its
    /// own engage threshold) cannot disagree about whether a hand-edited or
    /// older value such as 0.9 is on.
    static func nearestVisionUpscaleScaleOption(_ value: Float) -> Float {
        let scale = clampedVisionUpscaleScale(value)
        return visionUpscaleScaleOptions.min { abs($0 - scale) < abs($1 - scale) } ?? visionUpscaleScaleOff
    }

    /// `THRESHOLD_VISION_UPSCALE=<float|off>` (on a headset, set it in the Xcode
    /// scheme's environment): replaces the stored scale for this run.
    static let visionUpscaleOverride = ProcessInfo.processInfo.environment["THRESHOLD_VISION_UPSCALE"]

    /// The scale the override asks for; nil when it is unset or unusable.
    /// `off` is 1.0; a number is clamped but, unlike the setting, not snapped
    /// to an option, so any scale can be tried on a device.
    static func visionUpscaleOverrideScale(_ override: String? = visionUpscaleOverride) -> Float? {
        let trimmed = override?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if trimmed == "off" { return visionUpscaleScaleOff }
        if let value = Float(trimmed), value.isFinite { return clampedVisionUpscaleScale(value) }
        return nil
    }

    /// The upscale scale the renderer uses: the stored setting unless the
    /// environment override is set; anything unusable in the override
    /// (including `nan`/`inf`) is ignored. The override is only ever read
    /// here and never written back to the setting.
    ///
    /// `forcedOff` (a benchmark sweep, see `RenderSettings.visionUpscaleForcedOff`)
    /// wins over both: a sweep measures the direct path whatever the scheme's
    /// environment says.
    static func resolvedVisionUpscaleScale(_ stored: Float, override: String? = visionUpscaleOverride,
                                           forcedOff: Bool = false) -> Float {
        if forcedOff { return visionUpscaleScaleOff }
        return visionUpscaleOverrideScale(override) ?? nearestVisionUpscaleScaleOption(stored)
    }

    var scene = SceneQualityValues()

    subscript<Value>(dynamicMember path: WritableKeyPath<SceneQualityValues, Value> & Sendable) -> Value {
        get { scene[keyPath: path] }
        set { scene[keyPath: path] = newValue }
    }

    /// Runtime spelling retained for shader/UI callers; scene files use boundingShapeEnabled.
    var boundingSphereSkipEnabled: Bool {
        get { scene.boundingShapeEnabled }
        set { scene.boundingShapeEnabled = newValue }
    }

    var device = DeviceQualityValues()

    subscript<Value>(dynamicMember path: WritableKeyPath<DeviceQualityValues, Value> & Sendable) -> Value {
        get { device[keyPath: path] }
        set { device[keyPath: path] = newValue }
    }

    // MARK: - Validation

    mutating func clamp() {
        self.boundingShapeRadius = self.boundingShapeRadius.clamped(to: ControlCatalog.boundingShapeRadius)
        self.boundingShapeFogMode = self.boundingShapeFogMode.clamped(to: 0...2)
        self.boundingShapeShadowDepth = self.boundingShapeShadowDepth.clamped(
            to: ControlCatalog.boundingShapeShadowDepth
        )
        self.boundingShapeType = self.boundingShapeType.clamped(to: 0.0...SafetyBubbleShapePreset.maxStoredValue)
        self.boundToSpaceMode = self.boundToSpaceMode.clamped(to: 0...2)
        self.boundSpaceWidth = self.boundSpaceWidth.clamped(to: ControlCatalog.boundSpaceWidth)
        self.boundSpaceDepth = self.boundSpaceDepth.clamped(to: ControlCatalog.boundSpaceDepth)
        self.boundSpaceHeight = self.boundSpaceHeight.clamped(to: ControlCatalog.boundSpaceHeight)
        self.boundAmbientStrength = self.boundAmbientStrength.clamped(
            to: ControlCatalog.boundAmbientStrength
        )
        self.baseFractalIterations = self.baseFractalIterations.clamped(
            to: ControlCatalog.iterations.allowedIntegerRange
        )
        self.baseMaxRaySteps = self.baseMaxRaySteps.clamped(
            to: ControlCatalog.maxRaySteps.allowedIntegerRange
        )
        self.resolutionScale = self.resolutionScale.clamped(to: ControlCatalog.resolutionScale)
        self.renderQuality = Self.clampedVisionRenderQuality(self.renderQuality)
        self.visionUpscaleScale = Self.nearestVisionUpscaleScaleOption(self.visionUpscaleScale)
        self.visionPeripheralDetail = Self.nearestVisionPeripheralDetailOption(self.visionPeripheralDetail)
        self.coneMarchStrength = self.coneMarchStrength.clamped(to: ControlCatalog.coneMarchStrength)
        self.overRelaxationMax = self.overRelaxationMax.clamped(to: ControlCatalog.overRelaxationMax)
        self.distanceLODStrength = self.distanceLODStrength.clamped(
            to: ControlCatalog.distanceLODStrength
        )
    }

    // MARK: - Flat compatibility codec

    private static let sceneWireNames = ["boundingShapeEnabled": "boundingSphereSkipEnabled"]
    init() {}
    init(scene: SceneQualityValues, device: DeviceQualityValues) {
        self.scene = scene
        self.device = device
    }

    init(from decoder: Decoder) throws {
        self.init()
        scene = .legacyDefaults
        try ConfigField.decode(SceneQualityValues.fields, into: &scene, from: decoder, renaming: Self.sceneWireNames)
        // Old persisted domains without this key used native resolution. Fresh
        // installs still use the platform default declared above.
        self.resolutionScale = 1
        try ConfigField.decode(DeviceQualityValues.fields, into: &device, from: decoder)
        self.renderQuality = Self.clampedVisionRenderQuality(self.renderQuality)
        self.visionUpscaleScale = Self.nearestVisionUpscaleScaleOption(self.visionUpscaleScale)
        self.visionPeripheralDetail = Self.nearestVisionPeripheralDetailOption(self.visionPeripheralDetail)
        if self.tileSize == 2 { self.tileSize = 0 } // Removed Quad Shared mode.
    }

    func encode(to encoder: Encoder) throws {
        try ConfigField.encode(SceneQualityValues.fields, value: scene, to: encoder, renaming: Self.sceneWireNames)
        try ConfigField.encode(DeviceQualityValues.fields, value: device, to: encoder)
    }
}

/// Scene-owned DE budgets and containment, shared by runtime storage and files.
struct SceneQualityValues: Codable, Equatable, Sendable {
    var baseFractalIterations: Int = QualityConfig.defaultFractalIterations
    var baseMaxRaySteps: Int = QualityConfig.defaultMaxRaySteps
    // Self-shadowing. Off skips the two per-pixel shadow marches (a large saving
    // on every lit pixel) for flatter, faster lighting. On = full soft shadows.
    var shadowsEnabled: Bool = true
    // Bounding-sphere empty-space skip: reject rays that miss a sphere enclosing
    // the fractal before marching. Off by default — the bound is a generous
    // estimate, so it mainly culls background rays; too-tight a bound could clip
    // geometry. Experimental.
    var boundingShapeEnabled: Bool = false
    // Bounding shape (sphere) radius in model units; used while the skip is on.
    var boundingShapeRadius: Float = ControlCatalog.boundingShapeRadius.defaultValue
    // Bounding-edge treatment: 0 = off (hard clip), 1 = Ghost Fade (fades RGB
    // and, under passthrough, alpha too — translucent), 2 = Inner Shadow (fades
    // RGB only, stays opaque — the original pre-passthrough fog behavior).
    var boundingShapeFogMode: Int = 0
    // Inner Shadow band width, as a fraction of boundingShapeRadius (0...1).
    // Only used while boundingShapeFogMode == 2 (Ghost Fade keeps a fixed band).
    var boundingShapeShadowDepth: Float = 0.35
    // Bounding Shape family/preset — same encoding as SafetyBubbleConfig.shape:
    // 0...1 = sphere/cube morph, 2...6 = discrete platonic solids.
    var boundingShapeType: Float = 0.0
    // Bound to Space: clip the fractal to an assumed rectangular room in WORLD
    // meters — floor at y = 0 (the visionOS floor), footprint centered on the
    // user's starting position. Mode: 0 = Match Space (closed box), 1 = Ceiling
    // Open, 2 = Walls Open (see BoundToSpaceMode).
    var boundToSpaceEnabled: Bool = false
    var boundToSpaceMode: Int = 0
    var boundSpaceWidth: Float = 4.0
    var boundSpaceDepth: Float = 4.0
    var boundSpaceHeight: Float = 2.5
    var boundAmbientStrength: Float = 0.5 // room-derived ambient occlusion, 0 = off
    // Keep fog at a stable world-space distance when zooming out.
    var zoomFogCompensationEnabled: Bool = true
    // Per-scene cone marching opt-out. False marches this scene as if Cone
    // Marching strength were 0, whatever the device's setting; true leaves the
    // device's global switch and strength in charge. For scenes whose thin or
    // distant detail the widened hit threshold visibly inflates.
    var coneMarchingEnabled: Bool = true

    init() {}

    // Files predating the toggle used model-space fog. Overlay saved fields
    // on this baseline so explicit choices always win, including false.
    static let legacyDefaults: Self = {
        var values = Self()
        values.zoomFogCompensationEnabled = false
        return values
    }()

    static let fields: [ConfigField<Self>] = [
        ConfigField("baseFractalIterations", \.baseFractalIterations),
        ConfigField("baseMaxRaySteps", \.baseMaxRaySteps),
        ConfigField("shadowsEnabled", \.shadowsEnabled),
        ConfigField("boundingShapeEnabled", \.boundingShapeEnabled),
        ConfigField("boundingShapeRadius", \.boundingShapeRadius),
        ConfigField("boundingShapeFogMode", \.boundingShapeFogMode),
        ConfigField("boundingShapeShadowDepth", \.boundingShapeShadowDepth),
        ConfigField("boundingShapeType", \.boundingShapeType),
        ConfigField("boundToSpaceEnabled", \.boundToSpaceEnabled),
        ConfigField("boundToSpaceMode", \.boundToSpaceMode),
        ConfigField("boundSpaceWidth", \.boundSpaceWidth),
        ConfigField("boundSpaceDepth", \.boundSpaceDepth),
        ConfigField("boundSpaceHeight", \.boundSpaceHeight),
        ConfigField("boundAmbientStrength", \.boundAmbientStrength),
        ConfigField("zoomFogCompensationEnabled", \.zoomFogCompensationEnabled),
        ConfigField("coneMarchingEnabled", \.coneMarchingEnabled),
    ]

    init(from decoder: Decoder) throws {
        self = .legacyDefaults
        try ConfigField.decode(Self.fields, into: &self, from: decoder)
    }

    func encode(to encoder: Encoder) throws {
        try ConfigField.encode(Self.fields, value: self, to: encoder)
    }
}

@dynamicMemberLookup
struct SceneQualityState: Codable, Equatable, Sendable {
    var values: SceneQualityValues
    // Compatibility hints are not device preferences. A missing hint leaves the
    // destination's setting alone; resolution is never restored from a scene.
    var resolutionScale: Float?
    var tileSize: Int?
    var coneMarchStrength: Float?

    subscript<Value>(dynamicMember path: WritableKeyPath<SceneQualityValues, Value> & Sendable) -> Value {
        get { values[keyPath: path] }
        set { values[keyPath: path] = newValue }
    }

    init(values: SceneQualityValues = SceneQualityValues()) {
        self.values = values
    }
    init(_ config: QualityConfig) {
        values = config.scene
        resolutionScale = config.resolutionScale
        tileSize = config.tileSize
        coneMarchStrength = config.coneMarchStrength
    }

    private enum CodingKeys: String, CodingKey { case resolutionScale, tileSize, coneMarchStrength }
    init(from decoder: Decoder) throws {
        values = try SceneQualityValues(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        resolutionScale = try c.decodeIfPresent(Float.self, forKey: .resolutionScale)
        tileSize = try c.decodeIfPresent(Int.self, forKey: .tileSize)
        coneMarchStrength = try c.decodeIfPresent(Float.self, forKey: .coneMarchStrength)
    }

    func encode(to encoder: Encoder) throws {
        try values.encode(to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(resolutionScale, forKey: .resolutionScale)
        try c.encodeIfPresent(tileSize, forKey: .tileSize)
        try c.encodeIfPresent(coneMarchStrength, forKey: .coneMarchStrength)
    }
}

/// Destination-device acceleration and resolution preferences. Scene files
/// carry only the explicitly supported compatibility hints, never this value.
struct DeviceQualityValues: Equatable, Sendable {
    // Resolution / tiling
    var resolutionScale: Float = QualityConfig.defaultResolutionScale // minimumResolutionScale...maximumResolutionScale
    var renderQuality: Float = QualityConfig.visionDefaultRenderQuality // visionMinRenderQuality...visionMaxRenderQuality (visionOS compositor drawable scale). The floor is for probing max framerate / the adaptive governor.
    var tileSize: Int = 0              // 0=disabled (fragment), 8=adaptive hierarchical compute

    // Vision Pro foveated spatial upscale: per-axis fraction of the foveated
    // drawable region the scene is raymarched at before reconstruction.
    // 1.0 = off. Separate from `resolutionScale` (the Mac/iOS MetalFX input
    // scale) so a value left there by another platform's settings never
    // engages it.
    var visionUpscaleScale: Float = QualityConfig.visionDefaultUpscaleScale

    // Vision Pro: rays kept per axis at the edge of vision while Upscaling is
    // on. 1.0 = no falloff beyond the compositor's own foveation.
    var visionPeripheralDetail: Float = QualityConfig.visionPeripheralDetailFull

    // Vision Pro: auto-lower Render Quality to hold the frame rate, recovering
    // toward the slider (treated as a ceiling) when FPS has headroom. The slider
    // value is the maximum; the governor only renders at or below it. See
    // `AdaptiveRenderQualityController`.
    var adaptiveRenderQualityEnabled: Bool = QualityConfig.defaultAdaptiveRenderQualityEnabled

    // Vision Pro: while Auto Quality runs, also pick the Upscaling stop
    // (a gear under the governor's Render Quality throttle). The stored
    // `visionUpscaleScale` is the first gear. See `AutoUpscaleController`.
    var adaptiveUpscaleEnabled: Bool = QualityConfig.defaultAdaptiveUpscaleEnabled

    var bakeStableShaderParameters: Bool = true

    // Smart advance: grazing-aware lead-ahead sphere tracing. It replaces fixed
    // over-relaxation. On by default, see `defaultSmartAdvanceEnabled`.
    var smartAdvanceEnabled: Bool = QualityConfig.defaultSmartAdvanceEnabled

    // Cone marching strength (0...2): grow the march hit-threshold with ray
    // distance so each ray stops once the distance field falls within ~N pixels
    // of its projected footprint (after Mansour's ConeMarchingPen). 0 = off.
    // Higher = far geometry resolves in far fewer steps (faster) at the cost of
    // softening distant detail; near geometry always keeps full sharpness. The
    // baseline march is already a ~1-pixel cone, so meaningful strength scales the
    // footprint up to 12 px. Works on every render path.
    var coneMarchStrength: Float = QualityConfig.defaultConeMarchStrength

    // Cone-coverage anti-aliasing (CTSS-lite). Derives a silhouette edge-coverage
    // alpha from the cone footprint at the closest lateral approach and composites
    // the near-miss surface over the background. Decouples edge quality from the
    // Cone Marching threshold so that knob can run harder (fewer steps) without
    // blobby, inflated silhouettes. Softens outer edges only (no sub-pixel thin-
    // feature recovery). Fragment path only for now. Off by default.
    var coneCoverageAAEnabled: Bool = false

    // Over-relaxation ceiling (Keinert enhanced sphere tracing): the largest
    // step multiplier the auto-ramp may reach once geometry settles. 1.0 = plain
    // conservative sphere tracing (sharpest on thin features, slowest); higher
    // takes larger over-relaxed steps (faster, guarded by overstep-failure
    // retreat). The shader still clamps per fractal type. Default 1.4 = the
    // previous hardcoded ceiling.
    var overRelaxationMax: Float = 1.4

    // Distance-based iteration LOD: drop fractal iterations on faraway samples,
    // where the lost detail is already sub-pixel. 0 = off (full iterations
    // everywhere). Higher = more aggressive falloff — faster on deep/dense scenes
    // without inflating the silhouette the way cone marching does.
    var distanceLODStrength: Float = 0.0

    static let fields: [ConfigField<Self>] = [
        ConfigField("resolutionScale", \.resolutionScale),
        ConfigField("renderQuality", \.renderQuality),
        ConfigField("tileSize", \.tileSize),
        ConfigField("visionUpscaleScale", \.visionUpscaleScale),
        ConfigField("visionPeripheralDetail", \.visionPeripheralDetail),
        ConfigField("adaptiveRenderQualityEnabled", \.adaptiveRenderQualityEnabled),
        ConfigField("adaptiveUpscaleEnabled", \.adaptiveUpscaleEnabled),
        ConfigField("bakeStableShaderParameters", \.bakeStableShaderParameters),
        ConfigField("smartAdvanceEnabled", \.smartAdvanceEnabled),
        ConfigField("coneMarchStrength", \.coneMarchStrength),
        ConfigField("coneCoverageAAEnabled", \.coneCoverageAAEnabled),
        ConfigField("overRelaxationMax", \.overRelaxationMax),
        ConfigField("distanceLODStrength", \.distanceLODStrength),
    ]

}
