//
//  FormulaEditorModel.swift
//  Threshold
//
//  UI-free engine of the live formula editor. Owns the two-speed loop:
//
//  INSTANT (every keystroke, <1 ms): parse `// @param` pragmas + derive the
//  DE_<stem> pair → re-register the draft in the catalogs → the parameter
//  sliders regenerate this frame via the registration-token invalidation.
//  The renderer is untouched — it keeps drawing the last good library.
//
//  DEBOUNCED (0.9 s after the last edit, or Compile Now): validate() +
//  pragma/stem pre-flight (free), then hand the draft to
//  `AppModel.installEmbeddedFormulaForLiveEdit` (tens-of-seconds Metal
//  compile on a cold editor — the synthesized source is ~400 KB; latest-wins
//  with one compile in flight and at most one pending). On
//  failure the compile log is mapped back to user-source lines; the previous
//  shader keeps rendering.
//
//  Invariant (SpaceWarpStackCodegen post-mortem): parameter VALUES always
//  flow through the per-frame formulaParams[16] uniforms. A compile changes
//  CODE only, so the instant UI and the slow shader can disagree for seconds
//  with zero rendering breakage.
//
//  Superseded draft libraries may remain in CustomShaderCompiler's bounded
//  in-memory LRU cache so recently used drafts can be restored cheaply.
//

import Foundation
import Observation

@MainActor
@Observable
final class FormulaEditorModel {

    enum Status: Equatable {
        /// Nothing to compile yet (fresh model, or draft never activated).
        case idle
        /// Pragma/stem problems block compilation; see `pragmaDiagnostics`
        /// and `stemDerivation`.
        case blockedByParseIssues
        /// A Metal compile is running (or queued behind one in flight).
        case compiling
        /// The current draft compiled and is rendering.
        case live
        /// The last compile failed; see `compileDiagnostics`.
        case compileFailed
        /// Custom scenes are disabled in Settings → General.
        case disabled
        /// The renderer hasn't bound its activation handler yet.
        case rendererUnavailable
    }

    // MARK: - Draft state (observable)

    var effectKind: EffectKind { loadedDefinition?.effectKind ?? .fractal }
    var studioTitle: String {
        switch effectKind {
        case .surface: String(localized: "Surface Effect Studio")
        case .filter: String(localized: "Filter Studio")
        case .atmosphere: String(localized: "Atmosphere Studio")
        default: String(localized: "Metal DE Studio")
        }
    }
    private(set) var formulaID: String
    private(set) var name: String
    private(set) var source: String
    private(set) var isDirty = false
    private(set) var status: Status = .idle
    private(set) var pragmaDiagnostics: [FormulaPragmaDiagnostic] = []
    private(set) var compileDiagnostics: [MetalCompileDiagnostic] = []
    private(set) var stemDerivation: FormulaStemDerivation = .missing
    private(set) var parsedParams: [FormulaParamDescriptor] = []
    /// Built-in equations open in manual mode because each runtime Metal build
    /// is intentionally heavyweight. Custom/live drafts keep the debounced loop.
    private(set) var automaticallyCompilesEdits = true
    /// The library file backing this draft, when it was loaded from (or has
    /// been saved to) the library.
    private(set) var savedEntry: FormulaLibraryEntry?
    /// Human-readable reason the last `saveReportingErrors()` failed; nil once a
    /// save succeeds or the draft changes.
    private(set) var saveErrorMessage: String?

    // MARK: - Dependencies

    /// Compile hook. Production wires `AppModel.installEmbeddedFormulaForLiveEdit`;
    /// tests inject a stub so the loop is exercised headlessly.
    var compileHandler: @MainActor (EmbeddedFormula) async -> LiveEditCompileOutcome
    /// Called on the instant path with each re-registered draft. Production
    /// wires `ControlStateStore.noteCustomFormulaDefinitionChanged`.
    var definitionChangedHandler: @MainActor (EmbeddedFormula) -> Void
    var compileDebounce: Duration = .milliseconds(900)

    private let library: FormulaLibraryStore?

    // MARK: - Compile-loop state

    private var debounceTask: Task<Void, Never>?
    private var loadedDefinition: EmbeddedFormula?
    private var compileTask: Task<Void, Never>?
    private var compileInFlight = false
    private var pendingCompile = false
    /// Set by `invalidate()`; no further compiles start and in-flight results
    /// are dropped.
    private(set) var isInvalidated = false
    /// Monotonic edit generation; results for stale generations are discarded.
    private var generation: UInt64 = 0
    /// The generation most recently published to the formula catalogs. A draft
    /// loaded in manual mode is intentionally unpublished until Compile Now.
    private var publishedDefinitionGeneration: UInt64?

    // MARK: - Init

    init(library: FormulaLibraryStore? = nil,
         compileHandler: @escaping @MainActor (EmbeddedFormula) async -> LiveEditCompileOutcome = { _ in .rendererUnavailable },
         definitionChangedHandler: @escaping @MainActor (EmbeddedFormula) -> Void = { _ in }) {
        self.library = library
        self.compileHandler = compileHandler
        self.definitionChangedHandler = definitionChangedHandler
        self.formulaID = "user.\(UUID().uuidString.lowercased())"
        self.name = String(localized: "New Formula")
        self.source = Self.newFormulaTemplate
        refreshParse()
    }

    // MARK: - Templates

    /// Starter source: a sphere-fold DE with the exact function signatures the
    /// dispatch arms call, plus a pragma the author can copy from.
    static let newFormulaTemplate = """
    // @param 0 "Scale" default=2.0 min=0.5 max=4.0 step=0.01
    // @param 1 "Min R²" default=0.25 min=0.01 max=1.0 step=0.01

    // Lean distance-only variant — called for every march step.
    FORCE_INLINE float DE_MyFormula_Dist(float3 pos, FormulaParams fp, float3x3 rot, int iterations) {
        float scale = max(fp.params[0], 0.1f);
        float minR2 = max(fp.params[1], 1e-4f);
        float3 p = pos;
        float dr = 1.0f;
        for (int i = 0; i < iterations; ++i) {
            p = clamp(p, -1.0f, 1.0f) * 2.0f - p;
            float r2 = dot(p, p);
            if (r2 < minR2) { float k = 1.0f / minR2; p *= k; dr *= k; }
            else if (r2 < 1.0f) { float k = 1.0f / r2; p *= k; dr *= k; }
            p = p * scale;
            dr = dr * scale + 1.0f;
        }
        return 0.5f * length(p) / max(abs(dr), 1e-6f);
    }

    // Orbit-tracking variant — feeds coloring. Keep the math identical.
    FORCE_INLINE float DE_MyFormula(float3 pos, FormulaParams fp, float3x3 rot,
                                    int iterations, int colorIterations,
                                    thread OrbitData& orbit) {
        float scale = max(fp.params[0], 0.1f);
        float minR2 = max(fp.params[1], 1e-4f);
        float3 p = pos;
        float dr = 1.0f;
        float trap = 1e20f;
        int trapIter = 0;
        float3 trapPos = pos;
        int trapIterations = min(max(colorIterations, 0), iterations);
        int i = 0;
        for (; i < iterations; ++i) {
            p = clamp(p, -1.0f, 1.0f) * 2.0f - p;
            float r2 = dot(p, p);
            if (r2 < minR2) { float k = 1.0f / minR2; p *= k; dr *= k; }
            else if (r2 < 1.0f) { float k = 1.0f / r2; p *= k; dr *= k; }
            p = p * scale;
            dr = dr * scale + 1.0f;
            if (i < trapIterations) {
                float r2t = dot(p, p);
                if (r2t < trap) { trap = r2t; trapIter = i; trapPos = p; }
            }
        }
        orbit.trap = trap;
        orbit.trapIteration = trapIter;
        orbit.trapPosition = trapPos;
        orbit.finalP = p;
        orbit.iterationsUsed = i;
        return 0.5f * length(p) / max(abs(dr), 1e-6f);
    }
    """

    // MARK: - Loading

    /// Reset to a fresh draft (New Formula) — new identity, template source,
    /// same handlers — and activate it.
    func startNewDraft() {
        if effectKind == .atmosphere {
            var draft = BundledAtmosphereEffects.heightFog
            draft.id = "user.atmosphere.\(UUID().uuidString.lowercased())"
            draft.name = String(localized: "New Atmosphere")
            load(draft)
            activate()
            return
        }
        if effectKind == .filter {
            var draft = BundledFilterEffects.posterize
            draft.id = "user.filter.\(UUID().uuidString.lowercased())"
            draft.name = String(localized: "New Filter")
            load(draft)
            activate()
            return
        }
        if effectKind == .surface {
            var draft = BundledSurfaceEffects.simple
            draft.id = "user.surface.\(UUID().uuidString.lowercased())"
            draft.name = String(localized: "New Surface Effect")
            load(draft)
            activate()
            return
        }
        loadedDefinition = nil
        setAutomaticallyCompilesEdits(true)
        formulaID = "user.\(UUID().uuidString.lowercased())"
        name = String(localized: "New Formula")
        source = Self.newFormulaTemplate
        savedEntry = nil
        isDirty = false
        compileDiagnostics = []
        refreshParse()
        activate()
    }

    /// Starter source for the scene-function contract: one distance estimate,
    /// drawn by the tiled compute raymarcher.
    static let newSceneFunctionTemplate = """
    // @param 0 "Power" default=8 min=2 max=12 step=0.1
    // @bounds 1.5
    // @stepScale 0.95

    // Scene function: the only thing to write is the distance estimate.
    // `params` holds the parameter slots declared above. @bounds is the radius
    // of a sphere around the origin that contains the shape; @stepScale times
    // the returned distance must never step past the surface.
    float sceneDE(float3 p, constant float *params, int iterations, float time) {
        const float power = params[0];
        float3 z = p;
        float dr = 1.0;
        float r = length(z);
        for (int i = 0; i < iterations; ++i) {
            r = length(z);
            if (r > 2.0 || r < 1e-5) break;
            const float theta = atan2(length(z.xy), z.z) * power;
            const float phi = atan2(z.y, z.x) * power;
            const float rPow = pow(r, power - 1.0);
            dr = rPow * power * dr + 1.0;
            z = rPow * r * float3(sin(theta) * cos(phi), sin(theta) * sin(phi), cos(theta)) + p;
        }
        r = length(z);
        return max(0.5 * log(max(r, 1e-5)) * r / dr, 1e-5);
    }
    """

    /// Starter source for a primitive: one distance to a solid. The
    /// `// @primitive` line is what makes it a primitive (see
    /// `EmbeddedFormula.isUserPrimitive`); the two DE functions stay as written.
    static let newPrimitiveTemplate = """
    // @primitive
    // @param 0 "Size" default=1 min=0.05 max=6 step=0.01
    // @param 1 "Corner Cut" default=1.3 min=1 max=1.8 step=0.01

    // A primitive is the distance from p to one solid. It is evaluated once,
    // after the transform stack: there is no iteration loop, and the
    // Transformations add the detail. The value must never be larger than the
    // true distance to the surface, or rays step through it. max() of two
    // such distances (an intersection) and min() (a union) keep that true.
    FORCE_INLINE float primitiveDistance(float3 p, FormulaParams fp) {
        float size = max(fp.params[0], 0.001f);
        float3 q = abs(p) - float3(size);
        float box = length(max(q, 0.0f)) + min(max(q.x, max(q.y, q.z)), 0.0f);
        float ball = length(p) - size * max(fp.params[1], 1.0f);
        return max(box, ball);
    }

    // Leave these two as they are: they hand primitiveDistance to the renderer.
    FORCE_INLINE float DE_MyPrimitive(float3 pos, FormulaParams fp, float3x3 rot,
                                      int iterations, int colorIterations,
                                      thread OrbitData& orbit) {
        (void)iterations; (void)colorIterations;
        float3 p = hasRot1Precomputed(fp) ? (rot * pos) : pos;
        float d = primitiveDistance(p, fp);
        orbit.trap = dot(p, p);
        orbit.trapIteration = 0;
        orbit.trapPosition = p;
        orbit.finalP = p;
        orbit.iterationsUsed = 1;
        return d;
    }

    FORCE_INLINE float DE_MyPrimitive_Dist(float3 pos, FormulaParams fp,
                                           float3x3 rot, int iterations) {
        (void)iterations;
        float3 p = hasRot1Precomputed(fp) ? (rot * pos) : pos;
        return primitiveDistance(p, fp);
    }
    """

    /// A fresh primitive draft, for the Studio and for the Primitives section's
    /// New Primitive card.
    static func newPrimitiveDraft() -> EmbeddedFormula {
        EmbeddedFormula(
            schemaVersion: EmbeddedFormula.currentSchemaVersion,
            kind: .fractal,
            id: "user.\(UUID().uuidString.lowercased())",
            name: "New Primitive",
            category: "My Primitives",
            functionStem: "MyPrimitive",
            metalSource: newPrimitiveTemplate,
            params: [],
            defaultIterations: 1,
            defaultColorIterations: 1,
            supportedEffectTagsRaw: [],
            shaderContract: FormulaShaderContract())
    }

    /// Reset to a fresh primitive draft and activate it.
    func startNewPrimitiveDraft() {
        load(Self.newPrimitiveDraft())
        setAutomaticallyCompilesEdits(true)
        activate()
    }

    /// Reset to a fresh scene-function draft and activate it. Mac and iPad
    /// only: the visionOS renderer has no tiled path.
    func startNewSceneFunctionDraft() {
        load(EmbeddedFormula(
            schemaVersion: EmbeddedFormula.currentSchemaVersion,
            kind: .fractal,
            id: "user.\(UUID().uuidString.lowercased())",
            name: String(localized: "New Scene Function"),
            category: "My Formulas",
            functionStem: EmbeddedFormula.sceneFunctionName,
            metalSource: Self.newSceneFunctionTemplate,
            params: [],
            defaultIterations: 8,
            supportedEffectTagsRaw: [],
            shaderContract: FormulaShaderContract(
                version: FormulaShaderContract.sceneFunctionVersion,
                sceneFunction: FormulaSceneFunctionOptions())))
        setAutomaticallyCompilesEdits(true)
        activate()
    }

    /// Begin editing an existing formula (library entry or scene-embedded).
    /// Legacy payloads without pragmas get pragma lines prepended so the
    /// source becomes the single authoring surface.
    func load(_ formula: EmbeddedFormula, savedEntry: FormulaLibraryEntry? = nil) {
        // Loading another equation supersedes every compile/debounce belonging
        // to the previous draft. In particular, focusing an already-open Studio
        // must not let an old compile switch the renderer after the new source
        // has appeared.
        debounceTask?.cancel()
        debounceTask = nil
        compileTask?.cancel()
        compileTask = nil
        compileInFlight = false
        pendingCompile = false
        generation &+= 1
        status = .idle
        compileDiagnostics = []
        saveErrorMessage = nil
        // A model that survived an earlier dismissal (cover teardown, sidebar
        // re-load) is invalidated forever unless `load` re-arms it: no publish,
        // no compile, status frozen at `.idle` with no diagnostic. Loading is
        // by definition a fresh editing session.
        isInvalidated = false
        publishedDefinitionGeneration = nil // force a fresh publish

        loadedDefinition = formula
        formulaID = formula.id
        name = formula.name
        let parsed = FormulaPragmaParser.parse(formula.metalSource)
        if parsed.hasPragmas || formula.params.isEmpty {
            source = formula.metalSource
        } else {
            source = FormulaPragmaParser.pragmaLines(for: formula.params)
                + "\n\n" + formula.metalSource
        }
        self.savedEntry = savedEntry
        isDirty = false
        refreshParse()
    }

    // MARK: - Editing (instant path)

    func setName(_ newName: String) {
        guard newName != name else { return }
        name = newName
        isDirty = true
        applyInstantUpdate()
    }

    func setSource(_ newSource: String) {
        guard newSource != source else { return }
        source = newSource
        isDirty = true
        applyInstantUpdate()
    }

    /// Activate the draft for the first time (editor opened): register it and
    /// kick the first compile without waiting for an edit.
    func activate() {
        applyInstantUpdate(immediateCompile: true)
    }

    /// Skip the debounce (Cmd-B / Compile Now).
    func compileNow() {
        debounceTask?.cancel()
        debounceTask = nil
        publishCurrentDefinitionIfNeeded()
        startCompileIfPossible()
    }

    func setAutomaticallyCompilesEdits(_ enabled: Bool) {
        guard automaticallyCompilesEdits != enabled else { return }
        automaticallyCompilesEdits = enabled
        if !enabled {
            debounceTask?.cancel()
            debounceTask = nil
        }
    }

    private func applyInstantUpdate(immediateCompile: Bool = false) {
        generation &+= 1
        refreshParse()

        // Register the draft so the parameter UI regenerates NOW, even while
        // the source itself is mid-edit or broken — sliders follow pragmas,
        // values ride the uniforms, the renderer stays on last-good code.
        publishCurrentDefinitionIfNeeded()

        if immediateCompile {
            compileNow()
        } else if automaticallyCompilesEdits {
            scheduleDebouncedCompile()
        }
    }

    /// Publish exactly once per edit generation. This also covers an untouched
    /// built-in loaded in manual mode: pressing Compile must register the draft
    /// before the renderer attempts to activate its custom fractal type.
    private func publishCurrentDefinitionIfNeeded() {
        guard !isInvalidated, publishedDefinitionGeneration != generation else { return }
        definitionChangedHandler(currentDraft())
        publishedDefinitionGeneration = generation
    }

    private func refreshParse() {
        let parsed = FormulaPragmaParser.parse(source)
        parsedParams = parsed.params
        pragmaDiagnostics = parsed.diagnostics
        stemDerivation = loadedDefinition?.usesSceneFunctionContract == true
            ? FormulaPragmaParser.deriveSceneFunctionStem(from: source)
            : FormulaPragmaParser.deriveFunctionStem(from: source, kind: effectKind)
    }

    /// The draft as it stands. The stem falls back to a placeholder while the
    /// source doesn't define a unique DE pair (registration tolerates it; the
    /// compile pre-flight blocks it with a diagnostic instead).
    func currentDraft() -> EmbeddedFormula {
        var draft = loadedDefinition ?? EmbeddedFormula(
            schemaVersion: EmbeddedFormula.currentSchemaVersion,
            kind: .fractal, id: formulaID, name: name, category: "My Formulas",
            functionStem: "PendingStem", metalSource: source, params: [],
            supportedEffectTagsRaw: [], shaderContract: FormulaShaderContract())
        draft.id = formulaID
        draft.name = name
        draft.functionStem = stemDerivation.stem ?? "PendingStem"
        draft.metalSource = source
        draft.params = parsedParams
        if draft.usesSceneFunctionContract {
            let loadedOptions = draft.sceneFunctionOptions
            draft.shaderContract?.sceneFunction = FormulaPragmaParser.sceneFunctionOptions(
                in: source, fallback: loadedOptions)
        }
        return draft
    }

    // MARK: - Compile loop (debounced path)

    private func scheduleDebouncedCompile() {
        debounceTask?.cancel()
        let delay = compileDebounce
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.debounceTask = nil
            self?.startCompileIfPossible()
        }
    }

    /// Stop the compile loop for good: the editor is being dismissed. Cancels
    /// the debounce and any in-flight compile so a slow Metal compile cannot
    /// land after the user has moved on (e.g. opened another custom scene).
    /// The renderer's activation path honours the cancellation and skips
    /// publishing the compiled library.
    func invalidate() {
        isInvalidated = true
        debounceTask?.cancel()
        debounceTask = nil
        compileTask?.cancel()
        compileTask = nil
        pendingCompile = false
        generation &+= 1
        if status == .compiling { status = .idle }
    }

    private func startCompileIfPossible() {
        guard !isInvalidated else { return }
        // Free pre-flight: pragma errors or an unresolved stem block the
        // tens-of-seconds compile before it starts.
        let hasPragmaErrors = pragmaDiagnostics.contains { $0.severity == .error }
        guard !hasPragmaErrors, stemDerivation.stem != nil else {
            status = .blockedByParseIssues
            return
        }

        // One compile in flight; the newest draft compiles right after.
        guard !compileInFlight else {
            pendingCompile = true
            return
        }
        compileInFlight = true
        status = .compiling
        let draft = currentDraft()
        let startedGeneration = generation

        compileTask = Task { [weak self] in
            guard let self else { return }
            let outcome = await self.compileHandler(draft)
            guard !Task.isCancelled, !self.isInvalidated else { return }
            self.finishCompile(outcome: outcome, startedGeneration: startedGeneration, draft: draft)
        }
    }

    private func finishCompile(outcome: LiveEditCompileOutcome,
                               startedGeneration: UInt64,
                               draft: EmbeddedFormula) {
        compileInFlight = false

        // A newer draft is waiting: chain into it and discard this result's
        // diagnostics (they describe superseded source).
        if pendingCompile {
            pendingCompile = false
            startCompileIfPossible()
            return
        }

        // Edits arrived while compiling but the debounce hasn't fired yet:
        // this result is stale for status purposes; let the debounce decide.
        guard startedGeneration == generation else { return }

        switch outcome {
        case .ready:
            compileDiagnostics = []
            status = .live
        case .disabled:
            status = .disabled
        case .rendererUnavailable:
            status = .rendererUnavailable
        case .invalid(let error):
            compileDiagnostics = [MetalCompileDiagnostic(
                userLine: nil, column: nil, severity: .error,
                message: String(describing: error), rawLine: "")]
            status = .compileFailed
        case .compileFailed(let error):
            let rawLog = (error as NSError).localizedDescription
            // Surface effects and scene functions compile behind a `#line 1`
            // with their own file name, so their log lines are already the
            // user's line numbers.
            let userFileName: String? = draft.effectKind == .surface ? "surface_effect.metal"
                : draft.effectKind == .filter ? CustomFilterPipelines.userSourceFileName
                : draft.effectKind == .atmosphere ? CustomShaderCompiler.atmosphereUserSourceFileName
                : draft.usesSceneFunctionContract ? TiledRaymarchCompiler.userSourceFileName : nil
            let log = userFileName.map { rawLog.replacingOccurrences(of: "\($0):", with: "program_source:") } ?? rawLog
            let startLine = userFileName != nil ? 1 : CustomShaderCompiler.fractalUserSourceStartLine(
                fractal: draft, spaceWarp: nil)
            let lineCount = draft.metalSource.reduce(into: 1) { count, ch in
                if ch == "\n" { count += 1 }
            }
            let parsed = MetalCompileLogParser.parse(
                log: log, userSourceStartLine: startLine, userSourceLineCount: lineCount)
            compileDiagnostics = parsed.isEmpty
                ? [MetalCompileDiagnostic(userLine: nil, column: nil, severity: .error,
                                          message: log, rawLine: log)]
                : parsed
            status = .compileFailed
        }
    }

    // MARK: - Persistence

    /// Serialize the parsed pragmas into the params array and write to the
    /// library. Every existing `.threshfx` consumer reads the JSON params,
    /// so saved files work in older app versions too.
    @discardableResult
    func save() throws -> FormulaLibraryEntry? {
        guard let library else { return nil }
        let entry = try library.save(currentDraft())
        savedEntry = entry
        isDirty = false
        saveErrorMessage = nil
        return entry
    }

    /// UI entry point for Save: never throws, records the failure in
    /// `saveErrorMessage` so the editor can show it instead of silently
    /// leaving the draft unsaved. Returns true on success.
    @discardableResult
    func saveReportingErrors() -> Bool {
        do {
            try save()
            return true
        } catch {
            saveErrorMessage = String(localized: "Couldn't save formula: \(error.localizedDescription)")
            return false
        }
    }
}
