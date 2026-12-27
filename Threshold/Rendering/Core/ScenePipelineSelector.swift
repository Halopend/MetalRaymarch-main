//
//  ScenePipelineSelector.swift
//  Threshold
//
//  Which pipeline draws the scene this frame, and which to compile next. One
//  policy for the Mac/iPhone/iPad and Vision Pro renderers; each keeps only its
//  own compile queue, caches and pipeline descriptor.
//
//  A scene has up to three kinds of pipeline, all drawing the same image:
//
//  - `switches`: the structural constants plus the scene's switches (on/off
//    flags, types, counts). This is a scene's first compile. Over the 66
//    bundled scenes the switches alone cut GPU time by 29% (M1 Pro, 1080p),
//    and dragging a slider never invalidates them.
//  - `plain`: the structural constants alone. Compiled last, when nothing on
//    screen is waiting; it draws while a flipped switch recompiles.
//  - `parameters`: every value that has settled (ShaderParameterBakeTracker),
//    with or without the transform stack's (WarpStackBakeJudge).
//
//  Switches come from the settings, not from a written uniform buffer, so
//  startup can compile the right pipeline before there is a frame to draw. A
//  pipeline is drawn only if its values equal the bytes the draw binds.
//

import Foundation

struct ScenePipelineVariant: Sendable {
    enum Kind: Sendable { case plain, switches, parameters }
    let kind: Kind
    let key: String
    var plan: ShaderParameterBakePlan?
}

struct ScenePipelineSelector {
    /// Benchmark launches switch these off to time one against the other.
    struct Options {
        var bakesSwitches = true
        var bakesParameters = true
    }

    /// The pipelines that need no settled values, before the frame is written.
    struct Structural<Pipeline> {
        let key: String
        let plain: ScenePipelineVariant
        /// Nil when Bake Parameters is off.
        let switched: ScenePipelineVariant?
        let plainPipeline: Pipeline?
        let switchedPipeline: Pipeline?

        var pipeline: Pipeline? { switchedPipeline ?? plainPipeline }
        var firstCompile: ScenePipelineVariant { switched ?? plain }
        /// Missing pipelines in the order to build them. See `Selection.builds`.
        var builds: [ScenePipelineVariant] { pipeline == nil ? [firstCompile, plain] : [firstCompile] }
    }

    struct Selection<Pipeline> {
        enum Source: String { case parameters = "parameter-literals", standIn = "stand-in", switches, plain }
        /// Nil until the scene's first compile lands: draw a fallback.
        var pipeline: Pipeline?
        var source: Source?
        /// Set while a WarpStackBakeJudge trial runs: the GPU time goes to it.
        var trial: WarpStackTrialTag?
        /// Most wanted first. Build the first one that is missing and has not
        /// just failed; while it is in flight, ask for nothing behind it.
        var builds: [ScenePipelineVariant]

        /// `building` is what the renderer builds now, if anything. The spare
        /// plain pipeline is no news once the scene has one of its own.
        func status(building: ScenePipelineVariant.Kind?) -> ShaderStatus {
            let isBaked = source == .parameters || source == .standIn
            return ShaderStatus(level: pipeline == nil ? .compiling : isBaked ? .baked : .ready,
                                isBuilding: building != nil && (pipeline == nil || building != .plain))
        }
    }

    let judge = LockedWarpStackBakeJudge()
    private var tracker = ShaderParameterBakeTracker()
    private var switches = FirstCompileSwitches()
    /// The last Bake press acted on (`AppModel.shaderBakeRequests`), and
    /// whether its bake is held while Bake Parameters is off.
    private var seenBakeRequest: UInt64?
    private var manualBake = false
    private var lightPlan: (fullKey: String, plan: ShaderParameterBakePlan?)?

    /// `key` identifies the structural constants. `lookup` returns a pipeline
    /// that is already built.
    mutating func structural<Pipeline>(
        key: String, settings: RenderSettingsSnapshot, platform: FirstCompileSwitches.PlatformInputs = .init(),
        sceneGeneration: UInt64? = nil, options: Options = .init(), at time: TimeInterval,
        lookup: (ScenePipelineVariant) -> Pipeline?
    ) -> Structural<Pipeline> {
        // A bake benchmark compares its own groups of values against `plain`.
        let bakes = settings.bakeStableShaderParameters && options.bakesSwitches
            && !BakeArmControl.isActive
        let plan = bakes ? switches.observe(FirstCompileSwitches.uniforms(for: settings, platform: platform),
                                            drivers: settings.shaderParameterDrivers,
                                            sceneGeneration: sceneGeneration, at: time) : nil
        let plain = ScenePipelineVariant(kind: .plain, key: key)
        let switched = plan.map { ScenePipelineVariant(kind: .switches, key: key + "_SB" + $0.cacheKey, plan: $0) }
        return Structural(key: key, plain: plain, switched: switched,
                          plainPipeline: lookup(plain), switchedPipeline: switched.flatMap(lookup))
    }

    /// `first` and `second` are what the draw binds, one per eye.
    mutating func select<Pipeline>(
        _ structural: Structural<Pipeline>, first: Uniforms, second: Uniforms? = nil,
        settings: RenderSettingsSnapshot, sceneGeneration: UInt64? = nil, bakeRequest: UInt64 = 0,
        options: Options = .init(), at time: TimeInterval,
        lookup: (ScenePipelineVariant) -> Pipeline?
    ) -> Selection<Pipeline> {
        if bakeRequest != seenBakeRequest {
            // Presses from before this renderer existed are not for it.
            if seenBakeRequest != nil {
                tracker.bakeNow()
                manualBake = true
            }
            seenBakeRequest = bakeRequest
        }
        let bakes = (settings.bakeStableShaderParameters || manualBake) && options.bakesParameters
        let plan = bakes ? tracker.observe(first, second: second, settings: settings,
                                           sceneGeneration: sceneGeneration,
                                           automatic: settings.bakeStableShaderParameters, at: time) : nil
        // With Bake Parameters off, a pressed bake lasts until a value it holds changes.
        if manualBake, plan == nil, !tracker.isBakeRequested { manualBake = false }

        var result = Selection<Pipeline>(builds: structural.builds)
        if let pipeline = structural.switchedPipeline,
           structural.switched?.plan?.matches(first, second) == true {
            (result.pipeline, result.source) = (pipeline, .switches)
        } else if let pipeline = structural.plainPipeline {
            (result.pipeline, result.source) = (pipeline, .plain)
        }
        func parameters(_ plan: ShaderParameterBakePlan) -> ScenePipelineVariant {
            ScenePipelineVariant(kind: .parameters, key: structural.key + "_LB" + plan.cacheKey, plan: plan)
        }
        // While the wanted values settle or compile, an earlier bake whose
        // values all still hold draws the same image faster.
        func useStandIn() {
            guard bakes else { return }
            for earlier in tracker.standIns(first, second: second) {
                if let pipeline = lookup(parameters(earlier)) {
                    (result.pipeline, result.source) = (pipeline, .standIn)
                    return
                }
            }
        }
        // The first compile goes ahead of any bake.
        guard result.pipeline != nil, let plan else {
            if result.pipeline == nil { result.builds = [structural.firstCompile, structural.plain] }
            useStandIn()
            return result
        }

        let full = parameters(plan)
        // The same plan with the transform stack left as uniforms, when it
        // bakes stack words: the judge times both and keeps the faster.
        if lightPlan?.fullKey != full.key { lightPlan = (full.key, plan.leavingWarpStackUnbaked()) }
        let light = (lightPlan?.plan).map(parameters)
        let fullPipeline = lookup(full), lightPipeline = light.flatMap(lookup)
        let decision: WarpStackBakeJudge.Variant? = light == nil ? .full : judge.decision(for: structural.key)
        let choice = decision ?? judge.variantToDraw(for: structural.key, fullReady: fullPipeline != nil,
                                                     unbakedReady: lightPipeline != nil)
        if decision == nil, fullPipeline != nil, lightPipeline != nil {
            result.trial = WarpStackTrialTag(key: structural.key, variant: choice)
        }
        if let pipeline = choice == .full ? fullPipeline : lightPipeline {
            (result.pipeline, result.source) = (pipeline, .parameters)
            // An undecided trial needs the other variant too. `plain` comes last.
            result.builds = (decision == nil ? [full, light].compactMap { $0 } : [])
                + [structural.firstCompile, structural.plain]
        } else {
            result.builds = [structural.firstCompile, choice == .full ? full : (light ?? full)]
            useStandIn()
        }
        return result
    }
}
