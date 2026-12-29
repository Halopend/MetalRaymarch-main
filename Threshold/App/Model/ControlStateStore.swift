//
//  ControlStateStore.swift
//  Threshold
//
//  Local state that syncs with RenderSettings periodically to avoid lock contention.
//  Extracted from ContentView.swift for single-responsibility.
//

import SwiftUI
import simd

// MARK: - Gradient Library
// Isolated @Observable so gradient mutations don't invalidate ControlStateStore observers
@MainActor
@Observable
final class GradientLibrary {
    var savedCustomGradients: [GradientColorMap] = GradientLibrary.load()

    static func load() -> [GradientColorMap] {
        guard let data = UserDefaults.standard.data(forKey: "savedCustomGradients"),
              let gradients = try? JSONDecoder().decode([GradientColorMap].self, from: data) else { return [] }
        return gradients
    }

    func persist() {
        if let data = try? JSONEncoder().encode(savedCustomGradients) {
            UserDefaults.standard.set(data, forKey: "savedCustomGradients")
        }
    }
}

// MARK: - Cached UI Settings
// Local state that syncs with RenderSettings periodically to avoid lock contention
@MainActor
@Observable
final class ControlStateStore {
    private var parameterPipeline: ParameterPipeline?
    // ═══════════════════════════════════════════════════════════════════════════
    // MARK: - Domain Config Struct Backing Stores
    // These 7 structs replace ~84 individual stored properties.
    // Computed property shims below maintain backward compatibility with views.
    // ═══════════════════════════════════════════════════════════════════════════

    var color: ColorConfig = ColorConfig()
    var lighting: LightingConfig = LightingConfig()
    var audioReactive: AudioReactiveConfig = AudioReactiveConfig()
    /// Runtime-only mirror of RenderSettings' shared isolation projection.
    /// Deliberately absent from AudioReactiveConfig so it is never persisted.
    private(set) var isolatedMusicReactiveMappingID: UUID?
    var gesture: GestureConfig = GestureConfig()
    var safetyBubble: SafetyBubbleConfig = SafetyBubbleConfig()
    var handAttraction: HandAttractionConfig = HandAttractionConfig()
    var quality: QualityConfig = QualityConfig()
    var display: DisplayConfig = DisplayConfig()

    // ═══════════════════════════════════════════════════════════════════════════
    // MARK: - Geometry (target values, not in any config struct)
    // ═══════════════════════════════════════════════════════════════════════════

    var fractalType: FractalModelType = .mandelbox
    /// Short hash of the active `.threshfx` formula when `fractalType == .custom`,
    /// nil otherwise. `.custom` is a single sentinel type shared by every embedded
    /// formula, so this is what distinguishes "which one" for UI selection state.
    private(set) var activeCustomFormulaHash: String?
    private var customFormulaIsPrimitive = false
    /// How the active custom formula lays its controls out (`@section` lines).
    private(set) var customFormulaLayout: EffectControlLayout?

    /// The active custom formula is a primitive written in Metal Studio.
    var activeFormulaIsUserPrimitive: Bool {
        fractalType == .custom && customFormulaIsPrimitive
    }

    /// The base shape is a primitive (built-in seed or Studio primitive).
    var baseIsPrimitive: Bool {
        fractalType == .constructionPrimitive || activeFormulaIsUserPrimitive
    }

    /// Added scene objects also render on top of ordinary fractal formulas.
    var hasActivePrimitives: Bool { baseIsPrimitive || !scenePrimitives.isEmpty }

    var selectedPrimitive: FractalPrimitiveKind? {
        guard fractalType == .constructionPrimitive else { return nil }
        return FractalPrimitiveKind(rawSelector: FormulaCatalog.getParam(formulaParams, index: 0))
    }

    /// Whether Formula Iterations do anything for the active base shape.
    var usesFormulaIterations: Bool {
        fractalType.usesFormulaIterations && !activeFormulaIsUserPrimitive
    }
    var fractalScale: Float = 2.0
    var targetMinDistance: Float = 0.8
    var targetFoldingLimit: Float = 1.0
    var targetSphereRadius: Float = 0.5
    var formulaParams: FormulaParams = FractalModelType.mandelbox.defaultFormulaParams()
    var scenePrimitives: [ScenePrimitive] = []
    var primitiveRepeats: [PrimitiveRepeat] = []
    /// Main-actor mirror of the composable Transform stack. The values themselves
    /// are deliberately ignored by Observation: a slider sample must not invalidate
    /// the complete Transformations screen (lesson guide, every card, and every
    /// disclosure). Structural edits bump `spaceWarpStructureRevision`; live slider
    /// bindings read this mirror directly and keep their own native interaction state.
    @ObservationIgnored private(set) var spaceWarpStack: [SpaceWarpOpValue] = [] {
        didSet { spaceWarpPreviewRevision &+= 1 }
    }
    /// Only live transform grids and parameter rows subscribe to continuous edits.
    private(set) var spaceWarpPreviewRevision = 0
    private(set) var spaceWarpStructureRevision = 0
    var zoomControls = ZoomControlState()
    var zoomSetupUndo: ZoomSetupUndo?

    // === SAVED CUSTOM GRADIENTS (isolated in GradientLibrary to avoid observation cross-talk) ===
    let gradientLibrary = GradientLibrary()
    let transformGroupLibrary = TransformGroupLibrary()

    func deleteSavedGradient(at index: Int) {
        guard index >= 0 && index < gradientLibrary.savedCustomGradients.count else { return }
        gradientLibrary.savedCustomGradients.remove(at: index)
        gradientLibrary.persist()
    }
    
    func renameSavedGradient(at index: Int, to newName: String) {
        guard index >= 0 && index < gradientLibrary.savedCustomGradients.count else { return }
        gradientLibrary.savedCustomGradients[index].name = newName
        gradientLibrary.persist()
    }
    
    /// Overwrite a saved gradient's stops/settings with the current editor state
    func updateSavedGradient(at index: Int) {
        guard index >= 0 && index < gradientLibrary.savedCustomGradients.count else { return }
        let name = gradientLibrary.savedCustomGradients[index].name
        gradientLibrary.savedCustomGradients[index] = GradientColorMap(
            name: name, stops: color.gradientState.gradient.stops,
            mappingMode: color.gradientState.gradient.mappingMode,
            repeatCount: color.gradientState.gradient.repeatCount,
            offset: color.gradientState.gradient.offset,
            smoothing: color.gradientState.gradient.smoothing
        )
        gradientLibrary.persist()
    }
    
    func applySavedGradient(_ gradient: GradientColorMap) {
        color.gradientState.gradient = gradient
        color.gradientState.gradientPreset = nil  // Mark as custom
        settings?.gradientColorMap = gradient
    }
    
    // === LIVE STATS (synced from render settings periodically) ===
    // These eliminate direct appModel.renderSettings reads from SwiftUI views,
    // preventing lock contention on the main thread during body evaluation.
    var liveFractalIterations: Int = 9
    var liveMaxRaySteps: Int = 64
    var liveFractalScale: Float = 2.8
    var livePosition: SIMD3<Float> = .zero
    var liveDetailScale: Float = 1.0
    var liveWorldRotation: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    var orbitMode: RenderSettings.OrbitMode = .origin
    func setOrbitMode(_ mode: RenderSettings.OrbitMode) {
        orbitMode = mode
        settings?.orbitMode = mode
    }
    var orbitEnabled = false

    func setOrbitEnabled(_ enabled: Bool) {
        orbitEnabled = enabled
        settings?.orbitEnabled = enabled
    }

    var liveFPS: Double = 0  // Mirrors renderMetrics.fps without observing RenderMetrics directly
    
    private weak var _appModel: AppModel?
    private var syncTimer: Timer?
    private var syncReferenceCount = 0
    private weak var settings: RenderSettings?
    var renderSettings: RenderSettings? { settings }

    init(renderSettings: RenderSettings? = nil) {
        settings = renderSettings
        if renderSettings != nil {
            loadFromSettings()
        }
    }
    
    func startSync(with settings: RenderSettings, appModel: AppModel) {
        self.settings = settings
        self._appModel = appModel
        self.parameterPipeline = appModel.parameterPipeline
        loadFromSettings()
        syncReferenceCount += 1
        guard syncTimer == nil else { return }
        // `scheduledTimer` installs in the default run-loop mode, which pauses
        // while UIKit tracks a touch in the iPad inspector. Renderer input keeps
        // flowing during that pause, but observable values arrive in one burst
        // after tracking ends, making the controls look temporarily frozen.
        // Common modes keep the deliberately low-rate projection live without
        // increasing RenderSettings lock traffic.
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.syncLiveStats()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        syncTimer = timer
    }
    
    func stopSync() {
        syncReferenceCount = max(0, syncReferenceCount - 1)
        guard syncReferenceCount == 0 else { return }
        syncTimer?.invalidate()
        syncTimer = nil
    }
    
    private func syncLiveStats() {
        guard let appModel = _appModel else { return }
        refreshLiveStats(
            isAppActive: appModel.isAppActive,
            immersiveSpaceIsOpen: appModel.immersiveSpaceState == .open,
            fps: appModel.renderMetrics.fps
        )
    }

    /// Refreshes renderer-backed values without making SwiftUI evaluate locked
    /// `RenderSettings` properties. Desktop and mobile keep rendering in their
    /// windows; only visionOS needs an open immersive space for live values.
    func refreshLiveStats(isAppActive: Bool, immersiveSpaceIsOpen: Bool, fps: Double) {
        guard let settings,
              Self.shouldRefreshLiveStats(
                isAppActive: isAppActive,
                immersiveSpaceIsOpen: immersiveSpaceIsOpen
              ) else { return }
        // Twice a second: write only what moved, so an idle scene invalidates nothing.
        let iterations = settings.fractalIterations
        if liveFractalIterations != iterations { liveFractalIterations = iterations }
        let raySteps = settings.maxRaySteps
        if liveMaxRaySteps != raySteps { liveMaxRaySteps = raySteps }
        let scale = settings.fractalScale
        if liveFractalScale != scale { liveFractalScale = scale }
        let position = settings.position
        if livePosition != position { livePosition = position }
        let detailScale = settings.detailScale
        if liveDetailScale != detailScale { liveDetailScale = detailScale }
        refreshZoomControls()
        let rotation = settings.worldRotation
        if liveWorldRotation != rotation { liveWorldRotation = rotation }
        if liveFPS != fps { liveFPS = fps }
    }

    static func shouldRefreshLiveStats(isAppActive: Bool, immersiveSpaceIsOpen: Bool) -> Bool {
        guard isAppActive else { return false }
#if os(visionOS)
        return immersiveSpaceIsOpen
#else
        return true
#endif
    }
    
    func loadFromSettings() {
        guard let settings else { return }

        // ── Config struct snapshots ──
        // Only assign when changed (Equatable check) to suppress no-op @Observable invalidation.
        let newColor = settings.colorConfig
        if color != newColor { color = newColor }
        let newLighting = settings.lightingConfig
        if lighting != newLighting { lighting = newLighting }
        if orbitMode != settings.orbitMode { orbitMode = settings.orbitMode }
        if orbitEnabled != settings.orbitEnabled { orbitEnabled = settings.orbitEnabled }
        refreshZoomControls()
        let newAudioReactive = settings.audioReactiveConfig
        if audioReactive != newAudioReactive { audioReactive = newAudioReactive }
        let newIsolatedMappingID = settings.isolatedMusicReactiveMappingID
        if isolatedMusicReactiveMappingID != newIsolatedMappingID {
            isolatedMusicReactiveMappingID = newIsolatedMappingID
        }
        let newGesture = settings.gestureConfig
        if gesture != newGesture { gesture = newGesture }
        let newSafetyBubble = settings.safetyBubbleConfig
        if safetyBubble != newSafetyBubble { safetyBubble = newSafetyBubble }
        let newHandAttraction = settings.handAttractionConfig
        if handAttraction != newHandAttraction { handAttraction = newHandAttraction }
        let newQuality = settings.qualityConfig
        // Containment enable flags changed from OUTSIDE the UI (scene load,
        // immersion-style switch, external import): the Bounding card order
        // must follow the new flags instead of the user's last in-UI pick.
        // UI writes mutate `quality` in place first, so they never trip this.
        if Self.containmentFlags(of: newQuality) != Self.containmentFlags(of: quality) {
            containmentSectionFocus = Self.containmentFocus(
                of: newQuality,
                previous: containmentSectionFocus
            )
        }
        if quality != newQuality { quality = newQuality }
        let newDisplay = settings.displayConfig
        // Presets are outside an effect's equality: a re-imported effect that only changed them still shows.
        if display != newDisplay
            || display.surfaceEffect?.effect?.presets != newDisplay.surfaceEffect?.effect?.presets { display = newDisplay }

        // ── Geometry (target values, not in any config struct) ──
        let (geo, formula) = settings.geometryForControls
        if fractalType != geo.fractalType { fractalType = geo.fractalType }
        // Scene loads can change custom formulas without changing fractalType.
        // Inspect the marker once per source change, outside the render lock.
        let hash = geo.fractalType == .custom ? formula?.shortHash : nil
        if activeCustomFormulaHash != hash {
            activeCustomFormulaHash = hash
            customFormulaIsPrimitive = hash != nil && formula?.isUserPrimitive == true
            customFormulaLayout = hash == nil ? nil : formula?.controlLayout
        }
        formulaParams = geo.formulaParams
        let newScale = settings.targetFractalScale
        if fractalScale != newScale { fractalScale = newScale }
        let newMinDist = settings.targetMinDistance
        if targetMinDistance != newMinDist { targetMinDistance = newMinDist }
        let newFold = settings.targetFoldingLimit
        if targetFoldingLimit != newFold { targetFoldingLimit = newFold }
        let newSphere = settings.targetSphereRadius
        if targetSphereRadius != newSphere { targetSphereRadius = newSphere }
        if scenePrimitives != geo.scenePrimitives {
            scenePrimitives = geo.scenePrimitives
        }
        if primitiveRepeats != geo.primitiveRepeats {
            primitiveRepeats = geo.primitiveRepeats
        }
        let newSpaceWarpStack = settings.spaceWarpStack
        if spaceWarpStack != newSpaceWarpStack {
            let structureChanged = !Self.hasSameSpaceWarpStructure(
                spaceWarpStack,
                newSpaceWarpStack
            )
            spaceWarpStack = newSpaceWarpStack
            if structureChanged {
                spaceWarpStructureRevision &+= 1
            }
        }

    }
    
    @inline(__always)
    func push<T>(_ keyPath: WritableKeyPath<RenderSettings, T>, value: T) {
        settings?[keyPath: keyPath] = value
    }

    /// Starts, switches, or ends a temporary reactive-effect audition through
    /// the core RenderSettings state used by all platform renderers.
    @discardableResult
    func setMusicReactiveIsolation(_ mappingID: UUID?) -> Bool {
        guard let settings,
              settings.setMusicReactiveIsolation(mappingID) else { return false }
        isolatedMusicReactiveMappingID = settings.isolatedMusicReactiveMappingID
        return true
    }

    /// Commits authored mappings while keeping the transient isolation mirror
    /// coherent if the isolated mapping was removed or a preset replaced it.
    func setMusicReactiveMappings(_ mappings: [MusicReactiveMapping]) {
        audioReactive.musicReactiveMappings = mappings
        settings?.musicReactiveMappings = mappings
        isolatedMusicReactiveMappingID = settings?.isolatedMusicReactiveMappingID
    }

    /// True while music-reactive modulation is enabled and driving parameters.
    var isMusicReactiveActive: Bool { audioReactive.fractalAudioReactiveEnabled }

    /// Latest (base, resolved) snapshot for a modulated parameter, used by sliders
    /// to draw a live "derived value" ghost indicator. nil if the parameter has
    /// never been driven through the pipeline.
    func liveDerivedValue(for targetID: String) -> ParameterPipeline.LiveValue? {
        parameterPipeline?.liveValue(for: targetID)
    }

    func dispatchParameterOperation(_ operation: ParameterOperation) {
        parameterPipeline?.dispatchUI([operation], cache: self)
    }

    /// Mutates one Transform-stack instance by stable identity and commits the
    /// complete value array back to RenderSettings. Resolving the live slot from
    /// the UUID also recenters any music mapping after a reorder instead of
    /// accidentally targeting the transform that used to occupy that index.
    @discardableResult
    func updateSpaceWarpOp(
        id: UUID,
        _ mutate: (inout SpaceWarpOpValue) -> Void
    ) -> Bool {
        guard let settings else { return false }
        // Resolve against the authoritative live stack. A renderer-side scene
        // load or reorder can land between low-rate cache reconciliations; using
        // the mirror here would replay its stale ordering along with the edit.
        var updated = settings.spaceWarpStack
        guard let index = updated.firstIndex(where: { $0.id == id }) else { return false }
        let previous = updated[index]
        mutate(&updated[index])
        guard updated[index] != previous else { return true }
        settings.spaceWarpStack = updated
        spaceWarpStack = updated
        if zoomControls.motion.infiniteZoomEnabled, zoomControls.leadingRepeat != nil,
           RenderSettings.leadingRepeatSlot(in: updated) == nil {
            refreshZoomControls()
        }
        settings.requestMusicRecenter(targetID: ParameterTargetID.SpaceWarp.opStrength(slot: index))
        return true
    }

    /// Redraw the transform editor after its values were replaced wholesale
    /// (Reset). `loadFromSettings` only bumps the revision for structural
    /// changes, so sliders would otherwise keep showing the pre-reset values.
    func invalidateSpaceWarpPresentation() {
        spaceWarpStructureRevision &+= 1
    }

    /// Commits an add/remove/reorder/grouping edit and invalidates only consumers
    /// whose presentation depends on stack structure. Parameter-only mutations use
    /// `updateSpaceWarpOp` and intentionally avoid the revision bump.
    func replaceSpaceWarpStack(_ updated: [SpaceWarpOpValue]) {
        guard let settings else { return }
        // Map music against the renderer's current order, even if a scene
        // changed while a menu was open and the editor mirror is still stale.
        let old = settings.spaceWarpStack
        // Commit through the setter first (it truncates over-cap imports to
        // the GPU ABI) and mirror the POST-TRUNCATION truth, so the cache can
        // never diverge from what the renderer will execute.
        settings.spaceWarpStack = updated
        let committed = settings.spaceWarpStack
        // Music mappings address transform ops by SLOT INDEX. Without a remap,
        // inserting/reordering an op above a mapped slot silently re-points the
        // audio (and the ♪ badge) at whatever now occupies that index. Follow
        // the mapped OP by its stable UUID across the edit instead.
        let remapped = Self.remapSpaceWarpMusicMappings(
            settings.musicReactiveMappings,
            oldStack: old,
            newStack: committed
        )
        if remapped != settings.musicReactiveMappings {
            setMusicReactiveMappings(remapped)
        }
        let structureChanged = !Self.hasSameSpaceWarpStructure(spaceWarpStack, committed)
        spaceWarpStack = committed
        if structureChanged { spaceWarpStructureRevision &+= 1 }
        refreshZoomControls()
    }

    /// Follow slot-indexed music mappings across a stack structure edit:
    /// old slot → op UUID → new slot. A mapping whose op was deleted is
    /// dropped (its target no longer exists) rather than left pointing at an
    /// unrelated transform.
    private static func remapSpaceWarpMusicMappings(
        _ mappings: [MusicReactiveMapping],
        oldStack: [SpaceWarpOpValue],
        newStack: [SpaceWarpOpValue]
    ) -> [MusicReactiveMapping] {
        guard !oldStack.isEmpty else { return mappings }
        var output = mappings
        var dropped: [Int] = []
        for index in output.indices {
            guard let slot = output[index].target.spaceWarpSlot else { continue }
            guard oldStack.indices.contains(slot),
                  let newSlot = newStack.firstIndex(where: { $0.id == oldStack[slot].id }),
                  MusicReactiveTarget.allSpaceWarpCases.indices.contains(newSlot) else {
                dropped.append(index)
                continue
            }
            output[index].target = MusicReactiveTarget.allSpaceWarpCases[newSlot]
        }
        guard !dropped.isEmpty else { return output }
        let dropSet = Set(dropped)
        var result: [MusicReactiveMapping] = []
        result.reserveCapacity(output.count - dropSet.count)
        for (index, mapping) in output.enumerated() where !dropSet.contains(index) {
            result.append(mapping)
        }
        return result
    }

    func addScenePrimitive(_ kind: ScenePrimitiveKind) {
        guard scenePrimitives.count < ScenePrimitive.maximumCount else { return }
        var primitive = ScenePrimitive(kind: kind)
        // New objects remain immediately distinguishable while keeping the first
        // addition centered. Users can type exact values into the placement row.
        let column = scenePrimitives.count % 4
        primitive.position.x = Float(column) * 2.5
        scenePrimitives.append(primitive)
        settings?.scenePrimitives = scenePrimitives
    }

    @discardableResult
    func updateScenePrimitive(
        id: UUID,
        _ mutate: (inout ScenePrimitive) -> Void
    ) -> Bool {
        guard let index = scenePrimitives.firstIndex(where: { $0.id == id }) else {
            return false
        }
        mutate(&scenePrimitives[index])
        scenePrimitives[index].scale = min(max(scenePrimitives[index].scale, 0.01), 30)
        scenePrimitives[index].dimensions = simd_clamp(
            scenePrimitives[index].dimensions,
            SIMD3<Float>(repeating: 0.001),
            SIMD3<Float>(repeating: 30)
        )
        settings?.scenePrimitives = scenePrimitives
        return true
    }

    func removeScenePrimitive(id: UUID) {
        scenePrimitives.removeAll { $0.id == id }
        settings?.scenePrimitives = scenePrimitives
    }

    /// The repeat the panel edits. Switching it off keeps its recipe.
    var primitiveRepeat: PrimitiveRepeat? { primitiveRepeats.first }

    /// Edits the repeat, adding the default one first if the scene has none.
    func updatePrimitiveRepeat(_ mutate: (inout PrimitiveRepeat) -> Void) {
        var edited = primitiveRepeats.first ?? PrimitiveRepeat()
        mutate(&edited)
        edited = edited.sanitized
        if primitiveRepeats.isEmpty { primitiveRepeats = [edited] } else { primitiveRepeats[0] = edited }
        settings?.primitiveRepeats = primitiveRepeats
    }

    /// Whether the primitive is drawn as a shell with empty space inside.
    var isPrimitiveHollow: Bool {
        FormulaCatalog.getParam(formulaParams, index: FractalPrimitiveKind.hollowIndex) > 0.5
    }

    func setPrimitiveHollow(_ on: Bool) {
        guard fractalType == .constructionPrimitive, let settings else { return }
        settings.setManualFormulaParamOverride(index: FractalPrimitiveKind.hollowIndex, value: on ? 1 : 0)
        let thickness = FractalPrimitiveKind.shellThicknessIndex
        // A scene that was never hollow has no thickness yet.
        if on, FormulaCatalog.getParam(settings.formulaParams, index: thickness) <= 0 {
            settings.setManualFormulaParamOverride(index: thickness, value: FractalPrimitiveKind.defaultShellThickness)
        }
        formulaParams = settings.formulaParams
    }

    var hasTransformsToRemove: Bool { !spaceWarpStack.isEmpty }

    /// Empties the Transform stack, with the music mappings that drove it.
    func removeAllTransforms() {
        replaceSpaceWarpStack([])
    }

    private static func hasSameSpaceWarpStructure(
        _ lhs: [SpaceWarpOpValue],
        _ rhs: [SpaceWarpOpValue]
    ) -> Bool {
        lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { left, right in
            left.id == right.id
                && left.type == right.type
                && left.groupID == right.groupID
                && left.groupEnabled == right.groupEnabled
                && left.groupIterations == right.groupIterations
                && left.groupMode == right.groupMode
                && left.groupName == right.groupName
                // The general Möbius form has its own editor and slot width.
                && (left.general != nil) == (right.general != nil)
        }
    }

    

    // ── GestureSlot-based binding helpers ──────────────────────────────────

    func gestureBinding(for slot: GestureSlot) -> GestureActionBinding {
        gesture.gestureBindings[slot.persistenceKey] ?? .core(.none)
    }

    func setGestureBinding(_ binding: GestureActionBinding, for slot: GestureSlot) {
        // RenderSettings.setBinding handles validation + mutual exclusion + persistence.
        settings?.setBinding(binding, for: slot)
        // Re-sync all 9 slots from the authoritative RenderSettings so the UI
        // reflects any cascade clears from mutual exclusion enforcement.
        if let settings = settings {
            for s in GestureSlot.allSlots {
                gesture.gestureBindings[s.persistenceKey] = settings.binding(for: s)
            }
        } else {
            gesture.gestureBindings[slot.persistenceKey] = binding
        }
    }

    func gestureSlot(for binding: GestureActionBinding) -> GestureSlot? {
        for slot in GestureSlot.allSlots {
            if gesture.gestureBindings[slot.persistenceKey] == binding { return slot }
        }
        return nil
    }

    @MainActor
    func pushFractalType(_ type: FractalModelType) {
        if let appModel = _appModel {
            appModel.switchFractalType(type)
            loadFromSettings()
            return
        }

        // Standalone previews/tests can construct a cache without AppModel.
        // Preserve the local fallback while production uses the canonical path.
        let oldType = settings?.fractalType
        settings?.fractalType = type
        if oldType != type {
            // Clear stale formula parameter layer stacks from the old type
            parameterPipeline?.clearFormulaStacks()
            if let settings {
                FractalDefaultsStore.applyFractalDefaults(for: type, to: settings)
            }
            loadFromSettings()
            // Reset now targets the freshly-selected type's defaults (not the
            // previously-loaded scene's type). Snapshot after defaults applied.
            _appModel?.rememberActiveResetPresetFromCurrent()
        }
    }

    /// Activate a custom (`.threshfx`-embedded) distance estimator: compiles it
    /// in the renderer if needed, then switches to `FractalModelType.custom` and
    /// resets shape parameters to the formula's own defaults — mirroring
    /// `pushFractalType`'s built-in behavior, but keyed by formula hash since
    /// `.custom` is a single shared enum case.
    @MainActor
    func pushCustomFormula(_ formula: EmbeddedFormula) {
        guard let appModel = _appModel else { return }
        Task { @MainActor in
            let result = await appModel.installEmbeddedFormulaIfNeededAndWait(formula, mayOpenEarly: true)
            guard result != .failed else { return }
            appModel.renderSettings.withSceneReplacement {
                settings?.fractalType = .custom
                parameterPipeline?.clearFormulaStacks()
                appModel.applyFractalDefaults(keepsView: formula.isUserPrimitive)
                appModel.renderSettings.selectFormulaShader(formula)
            }
            loadFromSettings()
            appModel.rememberActiveResetPresetFromCurrent()
        }
    }

    /// Re-register an edited custom formula definition in place — same
    /// formula id, new source and/or params — and regenerate the parameter UI
    /// without losing slider values. This is the live-editing path: unlike
    /// `pushCustomFormula` it never applies fractal defaults wholesale.
    ///
    /// Values are preserved BY INDEX: a param index that exists in both the
    /// old and new definitions keeps its current value; indices new to the
    /// draft get the draft's declared default. Layer stacks are cleared so
    /// gesture/music layers can't keep the old definition's ranges.
    @MainActor
    func noteCustomFormulaDefinitionChanged(_ draft: EmbeddedFormula) {
        let previousIndices = Set(
            FormulaCatalog.shared.descriptor(for: .custom)?.params.map(\.index) ?? []
        )

        FormulaCatalog.shared.registerEphemeral(draft)
        parameterPipeline?.clearFormulaStacks()

        if let settings {
            var params = settings.formulaParams
            for param in draft.params where !previousIndices.contains(param.index) {
                FormulaCatalog.setParam(&params, index: param.index, value: param.default)
            }
            settings.formulaParams = params
        }
        loadFromSettings()
    }

    /// Select a trusted analytic primitive from the bundled Metal library while
    /// retaining its EmbeddedFormula payload for scene attribution/portability.
    ///
    /// The repeat stays while seeds are switched, even where the type's stored
    /// defaults replace the geometry. `recipe` sets a new one with the seed.
    /// A hollow shape stays hollow too, unless `resetsShell`. The view never moves.
    @MainActor
    func pushConstructionPrimitive(_ primitive: FractalPrimitiveKind, repeating recipe: PrimitiveRepeat? = nil,
                                   resetsShell: Bool = false) {
        var authoredParams = primitive.bundledFormulaParams
        if fractalType == .constructionPrimitive, !resetsShell {
            for index in [FractalPrimitiveKind.hollowIndex, FractalPrimitiveKind.shellThicknessIndex] {
                FormulaCatalog.setParam(&authoredParams, index: index,
                                        value: FormulaCatalog.getParam(formulaParams, index: index))
            }
        }
        let repeats = recipe.map { [$0] } ?? primitiveRepeats

        guard let appModel = _appModel else {
            settings?.fractalType = .constructionPrimitive
            settings?.formulaParams = authoredParams
            settings?.primitiveRepeats = repeats
            loadFromSettings()
            return
        }

        Task { @MainActor [authoredParams] in
            // Switch first: the canonical built-in path detaches any previous
            // runtime custom fractal. Apply type defaults before writing the
            // selected primitive params so defaults cannot replace it with Sphere.
            appModel.switchFractalType(.constructionPrimitive, keepsView: true)
            parameterPipeline?.clearFormulaStacks()
            appModel.applyFractalDefaults(keepsView: true)
            settings?.formulaParams = authoredParams
            settings?.primitiveRepeats = repeats
            let result = await appModel.installEmbeddedFormulaIfNeededAndWait(primitive.formula)
            guard result == .ready else { return }
            loadFromSettings()
            appModel.rememberActiveResetPresetFromCurrent()
        }
    }

    func pushGradientMap(_ map: GradientColorMap) {
        settings?.gradientColorMap = map
    }
    
    func applyGradientPreset(_ preset: GradientPreset) {
        settings?.applyGradientPreset(preset)
        // Preserve user mapping settings when switching presets
        let savedMode = color.gradientState.gradient.mappingMode
        let savedRepeat = color.gradientState.gradient.repeatCount
        let savedOffset = color.gradientState.gradient.offset
        let savedSmoothing = color.gradientState.gradient.smoothing
        color.gradientState.gradient = preset.makeGradient()
        color.gradientState.gradient.mappingMode = savedMode
        color.gradientState.gradient.repeatCount = savedRepeat
        color.gradientState.gradient.offset = savedOffset
        color.gradientState.gradient.smoothing = savedSmoothing
        color.gradientState.gradientPreset = preset
        let pp = preset.postProcessing
        color.colorSchemeSaturation = pp.saturation
        color.colorSchemeContrast = pp.contrast
        color.colorSchemeGamma = pp.gamma
    }
    
    /// Reset formula params to defaults for the current type and push.
    func resetFormulaParams() {
        parameterPipeline?.clearFormulaStacks()
        formulaParams = fractalType.defaultFormulaParams()
        if let settings, settings.isAnimationPlaying {
            settings.setManualFormulaParamOverrides((0..<16).map { FormulaCatalog.getParam(formulaParams, index: $0) })
            formulaParams = settings.formulaParams
        } else {
            settings?.formulaParams = formulaParams
        }
    }
    
    func reloadLightingEffects() {
        guard let settings = settings else { return }
        lighting = settings.lightingConfig
    }

    /// Route effect intensity/strength through the ParameterLayerStack so audio
    /// modulation combines additively with the slider value instead of overwriting it.
    func pushEffectParam(_ targetID: String, value: Float) {
        let op = ParameterOperation(
            targetID: targetID,
            source: .slider,
            value: value,
            frameIndex: 0
        )
        parameterPipeline?.dispatchUI([op], cache: self)
    }

    func commitHueRotationEffect() {
        push(\.hueRotationEffect, value: lighting.hueRotationEffect)
        pushEffectParam(ParameterTargetID.Effect.hueSpeed, value: lighting.hueRotationEffect.speed)
    }

    func commitPulseEffect() {
        push(\.pulseEffect, value: lighting.pulseEffect)
    }

    func commitGlowEffect() {
        guard let settings else { return }
        if settings.isAnimationPlaying {
            settings.manualOffsetGlowIntensity = lighting.glowEffect.intensity - settings.animationBaseGlowIntensity
            settings.glowEffect = lighting.glowEffect
        } else {
            push(\.glowEffect, value: lighting.glowEffect)
            pushEffectParam(ParameterTargetID.Effect.glow, value: lighting.glowEffect.intensity)
        }
    }

    func commitBloomEffect() {
        guard let settings else { return }
        if settings.isAnimationPlaying {
            settings.manualOffsetBloomStrength = lighting.bloomEffect.strength - settings.animationBaseBloomStrength
            settings.bloomEffect = lighting.bloomEffect
        } else {
            push(\.bloomEffect, value: lighting.bloomEffect)
            pushEffectParam(ParameterTargetID.Effect.bloom, value: lighting.bloomEffect.strength)
        }
    }

    func commitEdgeDetectionEffect() {
        guard let settings else { return }
        lighting.edgeDetectionEffect.normalize()
        settings.edgeDetectionEffect = lighting.edgeDetectionEffect
    }

    func commitFogEffect() {
        guard let settings else { return }
        if settings.isAnimationPlaying {
            settings.manualOffsetFogIntensity = lighting.fogEffect.intensity - settings.animationBaseFogIntensity
            settings.fogEffect = lighting.fogEffect
        } else {
            push(\.fogEffect, value: lighting.fogEffect)
            pushEffectParam(ParameterTargetID.Effect.fog, value: lighting.fogEffect.intensity)
        }
    }

    func commitSphericalInversion() {
        guard let settings else { return }
        settings.sphericalInversionMode = display.sphericalInversionMode
        settings.sphericalInversionRadius = display.sphericalInversionRadius
    }

    func commitSphereProjection() {
        guard let settings else { return }
        settings.sphereProjectionEnabled = display.sphereProjectionEnabled
        // Persist the base values via the direct setters, then route blend & radius
        // through the parameter layer stack so music/gesture compose additively with
        // the slider (and a slider edit recenters the music drift), mirroring fog/glow.
        settings.sphereProjectionBlend = display.sphereProjectionBlend
        settings.sphereProjectionRadius = display.sphereProjectionRadius
        pushEffectParam(ParameterTargetID.Space.sphereProjectionBlend, value: display.sphereProjectionBlend)
        pushEffectParam(ParameterTargetID.Space.sphereProjectionRadius, value: display.sphereProjectionRadius)
    }

    func commitPlatformRadius() {
        settings?.platformRadius = display.platformRadius
    }

    func setPlatformEnabled(_ enabled: Bool) {
        display.platformEnabled = enabled
        settings?.platformEnabled = enabled
    }

    /// The current containment mode, derived from the shape and authored-space
    /// enable flags. `.custom` is the manual combination with both enabled.
    var mixedContainment: MixedContainment {
        let bounded = quality.boundingSphereSkipEnabled
        let space = quality.boundToSpaceEnabled
        if bounded && space { return .custom }
        if bounded { return .bounded }
        if space { return .space }
        return .free
    }

    /// The containment system most recently put ON — via the Containment
    /// picker or a card's side toggle. Drives `containmentSectionOrder`: the
    /// card the user just selected rises to the top of the Bounding tab,
    /// directly under the picker, even when a second system stays on (Custom).
    /// Runtime-only UI state; `loadFromSettings` re-derives it whenever the
    /// enable flags change from the outside (scene load, immersion switch).
    private(set) var containmentSectionFocus: ContainmentSection?

    /// Display order of the containment cards under the Bounding tab's
    /// Containment picker: the top card follows the selection. The focused
    /// (most recently selected) system leads, then the other enabled systems,
    /// then the disabled ones — stable within each group. A focus whose
    /// system is no longer enabled is ignored in favor of the enabled ones.
    var containmentSectionOrder: [ContainmentSection] {
        // Capture the flags as locals so the predicate below needs no `self`.
        let bounded = quality.boundingSphereSkipEnabled
        let space = quality.boundToSpaceEnabled
        let isEnabled: (ContainmentSection) -> Bool = { section in
            switch section {
            case .shape: return bounded
            case .space: return space
            }
        }
        let rest = ContainmentSection.defaultOrder.filter { $0 != containmentSectionFocus }
        if let focus = containmentSectionFocus, isEnabled(focus) {
            return [focus] + rest.filter(isEnabled) + rest.filter { !isEnabled($0) }
        }
        return ContainmentSection.defaultOrder.filter(isEnabled)
            + ContainmentSection.defaultOrder.filter { !isEnabled($0) }
    }

    /// Apply a canonical containment mode from the top-bar picker: sets the
    /// shape and authored-space flags MUTUALLY EXCLUSIVELY. `.custom` is a
    /// derived, read-only state, so it's a no-op here (there's no canonical
    /// combo to set). Every flag touched is scene-persisted (FractalPreset), so
    /// the mode is captured on save. The picked mode's card rises to the top of
    /// the Bounding tab.
    func applyMixedContainment(_ mode: MixedContainment) {
        guard mode != .custom else { return }
        let bounded = (mode == .bounded)
        let space = (mode == .space)
        quality.boundingSphereSkipEnabled = bounded
        push(\.boundingSphereSkipEnabled, value: bounded)
        quality.boundToSpaceEnabled = space
        push(\.boundToSpaceEnabled, value: space)
        // The picked mode's card leads the Bounding tab (Free clears the lead).
        containmentSectionFocus = mode.sectionFocus
    }

    /// Toggle the bounding shape independently. It does not alter authored
    /// space; the combination becomes Custom.
    /// Turning it on promotes the Shape card to the top of the tab.
    func setBoundingShapeEnabled(_ on: Bool) {
        quality.boundingSphereSkipEnabled = on
        push(\.boundingSphereSkipEnabled, value: on)
        if on { containmentSectionFocus = .shape }
    }

    /// Toggle the authored room bound independently. Combining it with Shape
    /// intentionally produces the Custom state.
    /// Turning it on promotes the Bound to Space card to the top of the tab.
    func setBoundToSpaceEnabled(_ on: Bool) {
        quality.boundToSpaceEnabled = on
        push(\.boundToSpaceEnabled, value: on)
        if on { containmentSectionFocus = .space }
    }

    func commitGradientCycleEffect() {
        push(\.gradientCycleEffect, value: lighting.gradientCycleEffect)
    }

    func commitLightVariationRate() {
        push(\.lightVariationRate, value: lighting.lightVariationRate)
    }

    func commitLinearRailEffect() {
        push(\.linearRailEffect, value: lighting.linearRailEffect)
    }

    func commitFilterLayers() {
        lighting.filterLayers = Array(lighting.filterLayers.prefix(PostFilterLayer.maximumCount))
        for index in lighting.filterLayers.indices { lighting.filterLayers[index].normalize() }
        lighting.lightingPreset = .custom
        push(\.filterLayers, value: lighting.filterLayers)
        // A stand-in layer may have just been removed or replaced.
        _appModel?.refreshMissingContent()
        // Re-anchor music on the bundled layers' routed parameters, as a slider does.
        if lighting.bundledFilterLayerIndex(id: LightingConfig.kaleidoscopeEffectID) != nil {
            pushEffectParam(ParameterTargetID.Effect.kaleidoscopeSegments, value: lighting.kaleidoscopeSegments)
            pushEffectParam(ParameterTargetID.Effect.kaleidoscopeRotation, value: lighting.kaleidoscopeRotation)
            pushEffectParam(ParameterTargetID.Effect.kaleidoscopeSpin, value: lighting.kaleidoscopeSpin)
            pushEffectParam(ParameterTargetID.Effect.kaleidoscopeCentreX, value: lighting.kaleidoscopeCentreX)
            pushEffectParam(ParameterTargetID.Effect.kaleidoscopeCentreY, value: lighting.kaleidoscopeCentreY)
        }
        if lighting.bundledFilterLayerIndex(id: LightingConfig.godRaysEffectID) != nil {
            pushEffectParam(ParameterTargetID.Effect.godRaysIntensity, value: lighting.godRaysIntensity)
            pushEffectParam(ParameterTargetID.Effect.godRaysDecay, value: lighting.godRaysDecay)
            pushEffectParam(ParameterTargetID.Effect.godRaysLength, value: lighting.godRaysLength)
        }
    }

    /// The Iteration Glow atmosphere's Intensity (a uniform; no recompile).
    func setIterationGlowIntensity(_ value: Float) {
        guard let settings else { return }
        var effect = settings.surfaceEffect
        guard effect.atmosphere?.id == BundledAtmosphereEffects.iterationGlowID else { return }
        effect.setAtmosphereValue(ControlCatalog.iterationGlowIntensity.clamp(value), at: 0)
        settings.surfaceEffect = effect
        display.surfaceEffect = effect
        pushEffectParam(ParameterTargetID.Effect.iterationGlowIntensity, value: effect.atmosphereValue(at: 0))
    }

    func commitFoldSeamEffect() {
        lighting.foldSeamEffect.normalize()
        push(\.foldSeamEffect, value: lighting.foldSeamEffect)
        pushEffectParam(ParameterTargetID.Effect.foldSeamIntensity, value: lighting.foldSeamEffect.intensity)
        pushEffectParam(ParameterTargetID.Effect.foldSeamSharpness, value: lighting.foldSeamEffect.sharpness)
    }

    func commitModulators() {
        lighting.modulators = lighting.modulators.normalized()
        push(\.modulators, value: lighting.modulators)
    }

    func commitBeatFlashEffect() {
        push(\.beatFlashEffect, value: lighting.beatFlashEffect)
    }

    func commitJuliaDriftEffect() {
        push(\.juliaDriftEffect, value: lighting.juliaDriftEffect)
    }

    func commitColorSchemeSaturation() {
        guard let settings else { return }
        if settings.isAnimationPlaying {
            settings.manualOffsetSaturation = color.colorSchemeSaturation - settings.animationBaseSaturation
            settings.colorSchemeSaturation = color.colorSchemeSaturation
        } else {
            push(\.colorSchemeSaturation, value: color.colorSchemeSaturation)
            pushEffectParam(ParameterTargetID.Effect.saturation, value: color.colorSchemeSaturation)
        }
    }

    /// Gradient phase offset ("Color Offset"). Persists the base, then routes through
    /// the layer stack so music composes additively (and a slider edit recenters the
    /// music drift), mirroring saturation/sphere projection.
    func commitGradientOffset() {
        push(\.gradientOffset, value: color.gradientState.gradient.offset)
        pushEffectParam(ParameterTargetID.Effect.gradientOffset, value: color.gradientState.gradient.offset)
    }

    /// Fractal scale. Persists the base, then routes through the layer stack so
    /// an active music mapping composes with (rather than overwrites) the edit.
    func commitFractalScale() {
        push(\.targetFractalScale, value: fractalScale)
        pushEffectParam(ParameterTargetID.Core.fractalScale, value: fractalScale)
    }

    /// Trap / iteration color mix. Routed like `commitFractalScale`.
    func commitColorMix() {
        push(\.colorMix, value: color.colorMix)
        pushEffectParam(ParameterTargetID.Core.colorMix, value: color.colorMix)
    }

    /// Safety-bubble radius. Routed like `commitFractalScale`.
    func commitSafetyBubbleRadius() {
        push(\.safetyBubbleRadius, value: safetyBubble.radius)
        pushEffectParam(ParameterTargetID.Effect.safetyBubbleRadius, value: safetyBubble.radius)
    }

    // MARK: - Containment Section Ordering

    /// The containment enable flags as a comparable pair — the only
    /// QualityConfig fields that drive Bounding-tab card ordering. Used to
    /// detect flag changes made from outside the UI (scene load, immersion
    /// switch, external import), which re-derive the leading card.
    private static func containmentFlags(of quality: QualityConfig) -> (Bool, Bool) {
        (quality.boundingSphereSkipEnabled, quality.boundToSpaceEnabled)
    }

    /// Re-derive the focused (top) Bounding card after an external flag
    /// change. A single enabled system leads; Free clears the focus; the
    /// two-system (Custom) state keeps the previous focus.
    private static func containmentFocus(
        of quality: QualityConfig,
        previous: ContainmentSection?
    ) -> ContainmentSection? {
        switch (quality.boundingSphereSkipEnabled, quality.boundToSpaceEnabled) {
        case (true, false): return .shape
        case (false, true): return .space
        case (false, false): return nil
        case (true, true): return previous
        }
    }
}

// MARK: - Containment Section

/// One containment system's card in the Bounding tab: the Shape bound or the
/// authored-space bound. The cards are positioned by
/// `ControlStateStore.containmentSectionOrder` so the one matching the
/// Containment picker selection sits directly beneath the picker — see
/// `MixedContainment.sectionFocus`.
enum ContainmentSection: String, CaseIterable, Identifiable {
    case shape
    case space

    var id: String { rawValue }

    /// Stable fallback ordering when no system leads the selection: Space, then
    /// Shape. This mirrors the tab's original static layout.
    static let defaultOrder: [ContainmentSection] = [.space, .shape]
}

extension ControlStateStore {
    static func blendValueToSlider(_ value: Float) -> Float {
        sqrt(value.clamped(to: 0.0...1.0))
    }

    static func blendSliderToValue(_ slider: Float) -> Float {
        let clamped = slider.clamped(to: 0.0...1.0)
        return clamped * clamped
    }
}
