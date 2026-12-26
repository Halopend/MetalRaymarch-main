import CryptoKit
import Foundation

/// One immutable set of Metal function constants. Nil entries read the original
/// uniform. Values and indices both participate in pipeline cache identity.
struct ShaderParameterBakePlan: Sendable {
    let words: [UInt32?]
    let cacheKey: String
    fileprivate let bakedCount: Int
    private let expected: [UInt32]
    private let ranges: [Range<Int>]

    fileprivate init(words: [UInt32?]) {
        self.words = words
        var pairs: [UInt32] = [UInt32(words.count).littleEndian]
        var ranges: [Range<Int>] = []
        var start: Int?
        for (index, value) in words.enumerated() {
            if let value {
                if start == nil { start = index }
                pairs.append(UInt32(index).littleEndian)
                pairs.append(value.littleEndian)
            } else if let first = start {
                ranges.append(first..<index)
                start = nil
            }
        }
        if let start { ranges.append(start..<words.count) }
        self.ranges = ranges
        bakedCount = ranges.reduce(0) { $0 + $1.count }
        expected = words.map { $0 ?? 0 }
        cacheKey = pairs.withUnsafeBytes {
            Data(SHA256.hash(data: $0)).base64EncodedString()
        }
    }

    /// The words of `Uniforms.spaceWarpStack`.
    static let warpStackWords: Range<Int> = {
        let start = MemoryLayout<Uniforms>.offset(of: \.spaceWarpStack)! / 4
        return start..<(start + MemoryLayout<SpaceWarpStack>.size / 4)
    }()

    /// This plan with the transform stack left as uniforms, or nil when the
    /// plan bakes no stack word (nothing to compare) or nothing else.
    func leavingWarpStackUnbaked() -> ShaderParameterBakePlan? {
        // A benchmark arm says itself what is baked; no judge trial on top.
        if BakeArmControl.isActive { return nil }
        let stack = Self.warpStackWords
        guard stack.upperBound <= words.count, stack.contains(where: { words[$0] != nil }) else { return nil }
        var trimmed = words
        for index in stack { trimmed[index] = nil }
        guard trimmed.contains(where: { $0 != nil }) else { return nil }
        return ShaderParameterBakePlan(words: trimmed)
    }

    func matches(_ current: [UInt32?]) -> Bool {
        guard words.count == current.count else { return false }
        return words.indices.allSatisfy { words[$0] == nil || words[$0] == current[$0] }
    }

    /// Whether every baked value equals what a draw binds, in each eye.
    func matches(_ first: Uniforms, _ second: Uniforms? = nil) -> Bool {
        withUnsafePointer(to: first) { matchesUniforms($0) }
            && (second.map { eye in withUnsafePointer(to: eye) { matchesUniforms($0) } } ?? true)
    }

    /// Compare contiguous runs of baked bytes directly to the draw buffer.
    /// Any mismatch falls through to a full observation on this draw.
    fileprivate func matchesUniforms(_ uniforms: UnsafePointer<Uniforms>) -> Bool {
        guard words.count == MemoryLayout<Uniforms>.stride / 4 else { return false }
        let actual = UnsafeRawPointer(uniforms)
        return expected.withUnsafeBytes { bytes in
            for range in ranges {
                let offset = range.lowerBound * 4
                if memcmp(bytes.baseAddress! + offset, actual + offset, range.count * 4) != 0 {
                    return false
                }
            }
            return true
        }
    }
}

/// Owned by one rendering session. Every draw checks the actual GPU words,
/// including changes from custom parameters or sources without driver metadata.
struct ShaderParameterBakeTracker {
    /// Earlier plans kept as stand-ins. Match the literal pipeline caches.
    static let planHistoryLimit = 8
    private static let maxBreaks: UInt8 = 6

    /// Words the view scale feeds: march range and tolerance, and world-sized
    /// lengths expressed in model units. Zooming by hand moves them whether or
    /// not an animation does, so baking them recompiled the scene after every
    /// zoom. Rotating and moving change only matrices, which are never baked.
    static let viewScaleWords: IndexSet = {
        var words = IndexSet()
        func add<T>(_ field: KeyPath<Uniforms, T>) {
            let start = MemoryLayout<Uniforms>.offset(of: field)! / 4
            words.insert(integersIn: start..<(start + MemoryLayout<T>.size / 4))
        }
        add(\.marchEpsilonScale)
        add(\.maxViewDistance)
        add(\.safetyBubbleRadius)
        add(\.safetyBubbleFadeWidth)
        add(\.handField.radius)
        add(\.floorCenterRadius)
        add(\.precomputedFog.fog)
        return words
    }()

    /// The words of the primitive repeat's recipe, with its count.
    static let repeatWords: Range<Int> = {
        let start = MemoryLayout<Uniforms>.offset(of: \.sceneFields.primitiveRepeatCount)! / 4
        let records = MemoryLayout<Uniforms>.offset(of: \.sceneFields.primitiveRepeats)! / 4
        return start..<(records + MemoryLayout<PrimitiveRepeatGPU>.size * Int(kMaxPrimitiveRepeats) / 4)
    }()
    /// How long the whole recipe must hold still before it is baked. One
    /// slider moves most of its words, the shader only gains once every word
    /// is a literal (`bakedPrimitiveRepeatIsWhole`), and each bake is a
    /// pipeline compile of several seconds. Editing a recipe is a run of
    /// short drags with pauses between them, so the usual settle time
    /// compiled after nearly every pause.
    static let repeatSettleTime: TimeInterval = 4

    /// When the recipe was last edited, and the time before which a change
    /// to it belongs to a scene load and is not an edit.
    private var recipeEdited: TimeInterval = -.infinity
    private var recipeEditsCountFrom: TimeInterval = -.infinity

    private let settleTime: TimeInterval
    private let rebuildInterval: TimeInterval
    private let calmTime: TimeInterval
    private var lastTime: TimeInterval?
    private var nextBuild: TimeInterval = 0
    private var nextObservation: TimeInterval = 0
    private var eligibleCount = 0
    private var previous: [UInt32?] = []
    private var unchangedSince: [TimeInterval] = []
    private var plan: ShaderParameterBakePlan?
    private var capture: [UInt32?] = []
    private var drivers: ShaderParameterDrivers?
    private var dynamicWords = IndexSet()
    /// How often each word changed while baked. A repeat offender has to hold
    /// still for longer, so a value that keeps moving without a declared
    /// driver stays a uniform instead of forcing a recompile on every move.
    private var breaks: [UInt8] = []
    /// Newest last. Their pipelines may still be compiled.
    private var history: [ShaderParameterBakePlan] = []
    /// The benchmark arm the current plan was built for (`BakeArmControl`).
    private var armGeneration: UInt64 = 0
    /// Scene load the last observed draw belonged to.
    private var sceneGeneration: UInt64?
    /// `bakeNow` was called and its plan is not built yet.
    private(set) var isBakeRequested = false

    /// Bakes on the next observation whatever is being drawn: no settle time,
    /// no rebuild cooldown, earlier breaks forgiven. A word that is still
    /// moving breaks the plan on the following draw, as any edit does.
    mutating func bakeNow() {
        isBakeRequested = true
        nextObservation = 0
    }

    init(settleTime: TimeInterval = 0.75, rebuildInterval: TimeInterval = 1,
         calmTime: TimeInterval = 60) {
        self.settleTime = settleTime
        self.rebuildInterval = rebuildInterval
        self.calmTime = calmTime
    }

    /// Earlier plans whose every literal equals the bytes of this draw, most
    /// literals first. While the current plan settles or compiles, a pipeline
    /// already built for one of them draws the same image as the unbaked variant.
    func standIns(_ first: Uniforms, second: Uniforms? = nil) -> [ShaderParameterBakePlan] {
        history.filter { $0.matches(first, second) }.sorted { $0.bakedCount > $1.bakedCount }
    }

    /// The first break is free: one edit re-bakes after the normal settle time.
    private func requiredSettle(_ index: Int) -> TimeInterval {
        settleTime * Double(1 << max(0, Int(breaks[index]) - 1))
    }

    /// Whether a word has held still long enough to bake. The repeat's recipe
    /// settles as one: all of it, for `repeatSettleTime`, since `recipeChange`.
    /// The longer wait counts from the last edit only: a recipe that arrives
    /// with a scene is baked with the rest of that scene, in one plan.
    private func isSettled(_ index: Int, at time: TimeInterval, recipeChange: TimeInterval) -> Bool {
        guard Self.repeatWords.contains(index) else { return time - unchangedSince[index] >= requiredSettle(index) }
        return time - recipeChange >= requiredSettle(index)
            && time - recipeEdited >= min(Self.repeatSettleTime, settleTime * 16)
    }

    /// Starts over for a newly loaded scene. A load replaces many words at
    /// once: scored like edits, each counted as a break (after a few scenes a
    /// word had to hold still for up to 24 s), and the words both scenes
    /// shared were baked at once into a plan the next one replaced, with its
    /// compile holding up the queue. Now every word settles together and the
    /// scene gets one plan. Earlier plans stay available as stand-ins.
    mutating func sceneLoaded(at time: TimeInterval) {
        guard time.isFinite, !previous.isEmpty else { return }
        plan = nil
        for index in breaks.indices { breaks[index] = 0 }
        for index in unchangedSince.indices { unchangedSince[index] = time }
        // One observation more than the settle time, so words that only change
        // on the draw after this one are in the same plan.
        nextBuild = time + settleTime + min(0.125, settleTime)
        recipeEdited = -.infinity
        recipeEditsCountFrom = nextBuild
        nextObservation = 0
    }

    /// `sceneGeneration`: the scene load these uniforms were evaluated from
    /// (`EvaluatedSceneFrame.sceneGeneration`); a change calls `sceneLoaded`.
    mutating func observe(_ first: Uniforms, second: Uniforms? = nil,
                          settings: RenderSettingsSnapshot, sceneGeneration: UInt64? = nil,
                          automatic: Bool = true,
                          at time: TimeInterval) -> ShaderParameterBakePlan? {
        if BakeArmControl.isActive, armGeneration != BakeArmControl.generation {
            // Start from nothing and bake on the next draw, without settling.
            armGeneration = BakeArmControl.generation
            previous = []
            plan = nil
            history = []
            bakeNow()
        }
        if let sceneGeneration, sceneGeneration != self.sceneGeneration {
            if self.sceneGeneration != nil { sceneLoaded(at: time) }
            self.sceneGeneration = sceneGeneration
        }
        if drivers != settings.shaderParameterDrivers {
            drivers = settings.shaderParameterDrivers
            dynamicWords = settings.shaderParameterDrivers.excludedWords()
        } else if let plan, let lastTime, time >= lastTime, time < nextObservation,
                  withUnsafePointer(to: first, { plan.matchesUniforms($0) }),
                  second.map({ eye in withUnsafePointer(to: eye) { plan.matchesUniforms($0) } }) ?? true {
            self.lastTime = time
            return plan
        }
        ShaderParameterLayout.capture(first, second: second, into: &capture)
        for index in dynamicWords { capture[index] = nil }
        // Zero is scaled by nothing: an absent fog or bubble stays a literal.
        for index in Self.viewScaleWords where capture[index] != 0 { capture[index] = nil }
        if BakeArmControl.isActive { BakeArmControl.mask(&capture) }
        let result = update(capture, automatic: automatic, at: time)
        if BakeArmControl.isActive { BakeArmControl.notePlan(result) }
        // Live operands may become static, so periodically reconsider them even
        // when every existing literal matched. Reads of baked operands are exact on every draw.
        nextObservation = second == nil && result?.bakedCount == eligibleCount
            ? .infinity : time + min(0.125, settleTime)
        return result
    }

    /// `automatic` false (Bake Parameters off) builds a plan only for
    /// `bakeNow`: once a value it holds changes, the plan is gone until asked again.
    mutating func update(_ words: [UInt32?], automatic: Bool = true,
                         at time: TimeInterval) -> ShaderParameterBakePlan? {
        guard time.isFinite else { return nil }
        if previous.count != words.count || time < (lastTime ?? .infinity) {
            // Own a separate buffer so the render loop can refill its capture in place.
            previous = words.map { $0 }
            unchangedSince = Array(repeating: time, count: words.count)
            breaks = Array(repeating: 0, count: words.count)
            plan = nil
            nextBuild = time + settleTime
            lastTime = time
            return nil
        }
        lastTime = time

        let forced = isBakeRequested
        isBakeRequested = false
        let mayBuild = forced || (automatic && time >= nextBuild)
        var invalid = false
        var hasNewConstants = false
        eligibleCount = 0
        for index in words.indices {
            let current = words[index]
            if current != nil { eligibleCount += 1 }
            if current != previous[index] {
                // A long quiet spell forgives earlier breaks.
                if time - unchangedSince[index] >= calmTime { breaks[index] = 0 }
                previous[index] = current
                unchangedSince[index] = time
                if Self.repeatWords.contains(index), time >= recipeEditsCountFrom { recipeEdited = time }
            }
            if forced {
                breaks[index] = 0
                unchangedSince[index] = -.infinity
            }
        }
        if forced { recipeEdited = -.infinity }
        // The last time any word of the repeat's recipe changed.
        let recipeChange = Self.repeatWords.upperBound <= unchangedSince.count
            ? (unchangedSince[Self.repeatWords].max() ?? -.infinity) : -.infinity
        for index in words.indices {
            let current = words[index]
            let baked = plan?.words[index]
            if baked != nil && baked != current {
                invalid = true
                if breaks[index] < Self.maxBreaks { breaks[index] += 1 }
            }
            if mayBuild && current != nil && current != baked
                && isSettled(index, at: time, recipeChange: recipeChange) {
                hasNewConstants = true
            }
        }
        // Invalidate on the very first differing frame, even during the compile cooldown.
        if invalid { plan = nil }
        if mayBuild && (invalid || hasNewConstants) {
            let eligible = words.indices.map {
                isSettled($0, at: time, recipeChange: recipeChange) ? words[$0] : nil
            }
            if eligible.contains(where: { $0 != nil }) {
                let built = ShaderParameterBakePlan(words: eligible)
                plan = built
                history.removeAll { $0.cacheKey == built.cacheKey }
                history.append(built)
                if history.count > Self.planHistoryLimit { history.removeFirst() }
                nextBuild = time + rebuildInterval
            }
        }
        return plan
    }
}

/// The switches (`ShaderParameterLayout.switchWords`) a scene's first compile
/// bakes. They carry most of what baking gains and change only on a click, so
/// they need no settle time: a flipped switch is a new pipeline at once, and
/// the variant without them draws meanwhile.
struct FirstCompileSwitches {
    /// A switch that changes this often without a `calmTime` between changes is
    /// being driven by something. It stays a uniform, so it cannot compile forever.
    static let maxChanges: UInt8 = 3
    private static let calmTime: TimeInterval = 60

    private var plan: ShaderParameterBakePlan?
    private var drivers: ShaderParameterDrivers?
    private var dynamicWords = IndexSet()
    private var sceneGeneration: UInt64?
    private var capture: [UInt32?] = []
    /// By position in `switchWords`.
    private var previous: [UInt32?] = []
    private var changes: [UInt8] = []
    private var lastChange: [TimeInterval] = []

    /// Switches the settings do not hold.
    struct PlatformInputs {
        var benchCollectSteps: Int32 = 0
        var benchAblate: UInt32 = 0
        var passthroughBackground = false
    }

    /// Only the switches of the `Uniforms` that `assembleUniforms` builds for a
    /// frame, without its cameras and derived values.
    static func uniforms(for settings: RenderSettingsSnapshot, platform: PlatformInputs = .init()) -> Uniforms {
        var result = Uniforms()
        result.safetyBubbleEnabled = settings.safetyBubbleEnabled ? 1 : 0
        result.safetyBubbleFadeEnabled = settings.safetyBubbleFadeEnabled ? 1 : 0
        result.fractalType = settings.fractalType.rawValue
        result.sphericalInversionMode = settings.sphericalInversionMode.rawValue
        result.spaceWarpStack = settings.spaceWarpStack
        result.smartAdvanceEnabled = settings.smartAdvanceEnabled ? 1 : 0
        result.shadowsEnabled = settings.shadowsEnabled ? 1 : 0
        result.benchCollectSteps = platform.benchCollectSteps
        result.benchAblate = platform.benchAblate
        result.formulaParams = settings.formulaParams
        result.surfaceEffect = settings.surfaceEffect.uniforms
        result.colorScheme = settings.colorSchemeParams
        result.passthroughBackground = platform.passthroughBackground ? 1 : 0
        result.boundingFogEnabled = Int32(settings.boundingShapeFogMode)
        result.boundToSpaceMode = settings.resolvedBoundToSpaceMode
        result.sceneFields.scenePrimitiveCount = Int32(min(settings.scenePrimitives.count, Int(kMaxScenePrimitives)))
        result.sceneFields.primitiveRepeatCount = settings.fractalType == .constructionPrimitive
            && settings.primitiveRepeats.first?.gpuRecord(for: settings.formulaParams) != nil ? 1 : 0
        result.atmosphereEffect = settings.surfaceEffect.atmosphereUniforms
        return result
    }

    mutating func observe(_ uniforms: Uniforms, drivers: ShaderParameterDrivers,
                          sceneGeneration: UInt64? = nil, at time: TimeInterval) -> ShaderParameterBakePlan? {
        let switches = ShaderParameterLayout.switchWords
        let isNewScene = sceneGeneration != self.sceneGeneration || previous.count != switches.count
        if !isNewScene, self.drivers == drivers, let plan,
           plan.matches(uniforms) { return plan }

        if self.drivers != drivers {
            self.drivers = drivers
            dynamicWords = drivers.excludedWords()
        }
        ShaderParameterLayout.capture(uniforms, into: &capture)
        if isNewScene {
            self.sceneGeneration = sceneGeneration
            previous = switches.map { capture[$0] }
            changes = Array(repeating: 0, count: switches.count)
            lastChange = Array(repeating: -.infinity, count: switches.count)
        }
        var words = [UInt32?](repeating: nil, count: capture.count)
        for (position, word) in switches.enumerated() where !dynamicWords.contains(word) {
            if time - lastChange[position] >= Self.calmTime { changes[position] = 0 }
            if capture[word] != previous[position] {
                previous[position] = capture[word]
                changes[position] = min(Self.maxChanges, changes[position] + 1)
                lastChange[position] = time
            }
            if changes[position] < Self.maxChanges { words[word] = capture[word] }
        }
        plan = words.contains { $0 != nil } ? ShaderParameterBakePlan(words: words) : nil
        return plan
    }
}

private extension ShaderParameterDrivers {
    /// Rebuilt on assignment changes. Per-frame validation also covers a
    /// formula's derived values and direct slider edits outside the catalog.
    func excludedWords() -> IndexSet {
        var excluded = IndexSet()
        func exclude<T>(_ field: KeyPath<Uniforms, T>) {
            let start = MemoryLayout<Uniforms>.offset(of: field)! / 4
            excluded.insert(integersIn: start..<(start + MemoryLayout<T>.size / 4))
        }
        let params = MemoryLayout<Uniforms>.offset(of: \.formulaParams)! / 4
        func formulaSlot(_ index: Int?) {
            if let index, (0..<16).contains(index) { excluded.insert(params + index) }
            // A repeat's placement is worked out from the primitive's dimensions.
            if index != nil, fractalType == .constructionPrimitive { exclude(\.sceneFields.primitiveRepeats) }
        }
        func geometry(_ action: FingerGestureAction) {
            formulaSlot(geometryBindings?.index(for: action))
            switch action {
            case .minDistance:
                exclude(\.minDistance)
                exclude(\.precomputedFractal.scale)
            case .fractalScale:
                exclude(\.fractalScale)
                exclude(\.precomputedFractal.scale)
                exclude(\.precomputedFractal.absScalem1)
                exclude(\.precomputedFractal.absScalePow)
            case .sphereRadius:
                exclude(\.sphereRadius)
                exclude(\.precomputedFractal.sphereRadiusSq)
                exclude(\.precomputedFractal.invSphereRadiusSq)
            case .foldingLimit:
                exclude(\.foldingLimit)
                exclude(\.precomputedFractal.foldingLimit)
            case .grab, .translate, .none: break
            }
        }
        func formulaTarget(_ index: Int) {
            formulaSlot(index)
            if geometryBindings?.fractalScale == index { geometry(.fractalScale) }
            if geometryBindings?.minDistance == index { geometry(.minDistance) }
            if geometryBindings?.sphereRadius == index { geometry(.sphereRadius) }
            if geometryBindings?.foldingLimit == index { geometry(.foldingLimit) }
        }
        func target(_ id: String) {
            if let parsed = ParameterTargetID.parseFormulaID(id), parsed.fractalType == fractalType {
                formulaTarget(parsed.formulaIndex)
                return
            }
            switch id {
            case ParameterTargetID.Core.fractalScale: geometry(.fractalScale)
            case ParameterTargetID.Core.colorMix: exclude(\.colorMix)
            case ParameterTargetID.Core.iterations:
                exclude(\.fractalIterations)
                exclude(\.precomputedFractal.absScalePow)
            case ParameterTargetID.Effect.glow:
                exclude(\.glowIntensity)
                exclude(\.colorScheme.glowIntensity)
            case ParameterTargetID.Effect.bloom: exclude(\.colorScheme.bloomStrength)
            case ParameterTargetID.Effect.fog: exclude(\.precomputedFog.fog)
            case ParameterTargetID.Effect.saturation: exclude(\.colorScheme.saturation)
            case ParameterTargetID.Effect.hueSpeed: exclude(\.colorScheme.hueCyclePhase)
            case ParameterTargetID.Effect.safetyBubbleRadius: exclude(\.safetyBubbleRadius)
            case ParameterTargetID.Effect.gradientOffset: exclude(\.colorScheme.gradientOffset)
            case ParameterTargetID.Effect.foldSeamIntensity: exclude(\.foldSeams.intensity)
            case ParameterTargetID.Effect.foldSeamSharpness: exclude(\.foldSeams.sharpness)
            case ParameterTargetID.Effect.iterationGlowIntensity: exclude(\.atmosphereEffect.parameters.params.0)
            case ParameterTargetID.Space.sphereProjectionBlend: exclude(\.sphereProjectionBlend)
            case ParameterTargetID.Space.sphereProjectionRadius: exclude(\.sphereProjectionRadius)
            case ParameterTargetID.Space.spaceWarpStrength: exclude(\.spaceWarpStrength)
            case ParameterTargetID.Space.spaceWarpOriginX: exclude(\.spaceWarpParam1)
            case ParameterTargetID.Space.spaceWarpOriginY: exclude(\.spaceWarpParam2)
            case ParameterTargetID.Space.spaceWarpOriginZ: exclude(\.spaceWarpParam3)
            default: break
            }
        }
        func warpTarget(_ slot: Int, field: SpaceWarpField) {
            if field == .strength { exclude(\.spaceWarpStack.count) }
            guard let packed = packedWarpSlots[slot] else { return }
            let base = MemoryLayout<Uniforms>.offset(of: \.spaceWarpStack.ops)! / 4
                + packed.index * MemoryLayout<SpaceWarpOp>.stride / 4
            func operand(_ keyPath: KeyPath<SpaceWarpOp, Float>) {
                excluded.insert(base + MemoryLayout<SpaceWarpOp>.offset(of: keyPath)! / 4)
            }
            switch field {
            case .strength:
                operand(\.strength)
                // Rotate packs the cosine and sine of its angle.
                if packed.kind == .rotate { operand(\.p1); operand(\.p2) }
                // 4D Rotate packs the sine of its half angle.
                if packed.kind == .rotate4D { operand(\.p2) }
            case .param1, .param2:
                // These derivatives mirror precomputedGPUOp. A mapped ripple
                // phase, for example, leaves its frequency and axis eligible.
                if packed.kind == .coxeter || packed.kind == .icosahedralCut {
                    // p and q both feed n1/n2 and, for a honeycomb, p2 = n2.y.
                    operand(\.p1); operand(\.p2)
                    operand(\.axisX)
                    operand(\.axisY)
                } else if field == .param1 {
                    operand(\.p1)
                    // Shells bakes its offset as a distance (fraction × spacing).
                    if packed.kind == .sphereFold || packed.kind == .circle
                        || packed.kind == .shells
                        // Ring Wrap packs two operands from Copies.
                        || packed.kind == .ringWrap { operand(\.p2) }
                    if packed.kind == .tiling || packed.kind == .boxFold {
                        // Cell Size and Fold Limit scale every per-axis edge.
                        operand(\.axisX)
                        operand(\.axisY)
                        operand(\.axisZ)
                    }
                } else {
                    operand(\.p2)
                }
            case .param3:
                // Spiral Repeat packs Initial Radius as the length of its axis.
                operand(\.axisX); operand(\.axisY); operand(\.axisZ)
            case .axisX, .axisY, .axisZ:
                switch packed.kind {
                case .coxeter, .icosahedralCut:
                    // Size (axis.y) and the honeycomb order (axis.x) are folded into
                    // the mirror data in p2 / axisX / axisY; axisZ is the source angle.
                    if field == .axisZ { operand(\.axisZ) } else {
                        operand(\.p1); operand(\.p2); operand(\.axisX); operand(\.axisY)
                    }
                case .offsetFold, .translate, .inversion, .pinchBulge,
                     .tiling, .boxFold, .mirror, .mandelbulbStep:
                    // Raw per-component operands.
                    if field == .axisX { operand(\.axisX) }
                    if field == .axisY { operand(\.axisY) }
                    if field == .axisZ { operand(\.axisZ) }
                case .mandelboxStep:
                    // Fixed Radius also caps the packed Min Radius.
                    operand(\.axisX)
                    operand(\.p2)
                case .scaleRepeat:
                    operand(\.axisX)   // log of Initial Radius
                case .compressionShells:
                    // Flat Core packs the core and its slope divisor.
                    operand(\.axisX)
                    operand(\.axisY)
                default:
                    // Every other kind normalizes its axis.
                    operand(\.axisX)
                    operand(\.axisY)
                    operand(\.axisZ)
                }
            }
        }
        if let animatedRepeatSlot { warpTarget(animatedRepeatSlot, field: .param2) }
        for mapping in activeMappings {
            if let slot = mapping.target.spaceWarpSlot {
                warpTarget(slot, field: mapping.spaceWarpField)
            } else if let id = mapping.target.parameterTargetID(for: fractalType) {
                target(id)
            }
        }
        for binding in gestures.values {
            switch binding {
            case .core(let action): geometry(action)
            case .parameter(let parameter): target(parameter.parameterNodeID)
            case .parameterTriplet(let triplet) where triplet.fractalType == fractalType:
                formulaTarget(triplet.xFormulaIndex)
                formulaTarget(triplet.yFormulaIndex)
                formulaTarget(triplet.zFormulaIndex)
            case .parameterTriplet: break
            }
        }
        if playing {
            for action in [FingerGestureAction.minDistance, .foldingLimit, .sphereRadius, .fractalScale] {
                geometry(action)
            }
            for index in 0..<animatedFormulaCount { formulaSlot(index) }
            if keyframeChannels.contains(.iterations) { target(ParameterTargetID.Core.iterations) }
            if keyframeChannels.contains(.maxRaySteps) { exclude(\.maxRaySteps) }
            if keyframeChannels.contains(.projection) {
                exclude(\.sphereProjectionBlend)
                exclude(\.sphereProjectionRadius)
            }
        }
        if lightingPlay { exclude(\.colorMix) }
        if animatesGlow || lightingPlay { target(ParameterTargetID.Effect.glow) }
        if animatesBloom { target(ParameterTargetID.Effect.bloom) }
        if animatesFog { target(ParameterTargetID.Effect.fog) }
        if animatesSaturation { target(ParameterTargetID.Effect.saturation) }
        if animatesHue { target(ParameterTargetID.Effect.hueSpeed) }
        if animatesPulse { exclude(\.colorScheme.pulseCyclePhase) }
        if animatesGradient { exclude(\.colorScheme.gradientOffset) }
        if animatesFogColor { exclude(\.precomputedFog.color) }
        if animatesPalette {
            exclude(\.colorScheme.neonIntensity)
            exclude(\.colorScheme.hueFrequency)
            exclude(\.colorScheme.hueOffset)
            exclude(\.colorScheme.bandFrequency)
            exclude(\.colorScheme.glowSharpness)
            exclude(\.colorScheme.saturationPower)
        }
        if animatesSpotlight {
            exclude(\.precomputedLighting.spotLightPosition)
            exclude(\.precomputedLighting.lightIntensity)
        }
        if animatesSun { exclude(\.precomputedLighting.sunDir) }
        if animatesRail { exclude(\.boundingShapeCenter) }
        if let polarRotation {
            for index in polarRotation.indices { formulaSlot(index) }
        }
        if juliaDrift { for index in 9...11 { formulaSlot(index) } }
        return excluded
    }
}
