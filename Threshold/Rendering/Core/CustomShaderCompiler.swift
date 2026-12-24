//
//  CustomShaderCompiler.swift
//  Threshold
//
//  Runtime Metal compiler for embedded `.threshfx` distance estimators.
//
//  Strategy
//  --------
//  Apple's `MTLDevice.makeLibrary(source:)` cannot resolve `#include "..."` for
//  bundled headers. The self-contained compilation unit uses the shared ABI,
//  renderer assembly and declared formula dependencies from EmbeddedMetalSources.
//  Legacy formulas retain their implicit access to all bundled helpers. A
//  fragment profile preprocesses out compute-only modules for viewport/Quick Look.
//  The user's DE source from `EmbeddedFormula.metalSource` is spliced in before
//  `FractalFormulas.h`, and the dispatch switches gain a `case FractalTypeCustom`
//  arm via the marker comments `// __CUSTOM_DISPATCH_DIST__` and
//  `// __CUSTOM_DISPATCH_ORBIT__`.
//
//  Compiled libraries are kept in a small in-memory LRU by combined effect-set
//  hash, so switching among recently loaded `.threshfx` files is free without
//  retaining every live-editor generation for the life of the process.
//

import Foundation
@preconcurrency import Metal

/// Errors that can occur while compiling an embedded formula.
enum CustomShaderCompilerError: LocalizedError, CustomStringConvertible {
    // Banners and the import sheet read `localizedDescription`.
    var errorDescription: String? { description }

    case missingDispatchMarker(String)
    case metalCompileFailed(formula: String, detail: String)
    case libraryUnavailable

    var description: String {
        switch self {
        case .missingDispatchMarker(let m):
            return String(localized: "Embedded shader template is missing dispatch marker '\(m)'. Verify the Generate Metal Embeds build phase.")
        case .metalCompileFailed(let name, let detail):
            return String(localized: "Custom shader '\(name)' failed to compile: \(detail)")
        case .libraryUnavailable:
            return String(localized: "Custom shader library is unavailable (compiler not initialised).")
        }
    }
}

/// Compiles `EmbeddedFormula` payloads into runnable `MTLLibrary` instances.
///
/// Thread safety: this is an `actor`, so all cache access is serialized on the
/// compiler's executor. The owning `Renderer` actor obtains libraries via
/// `library(forFractal:spaceWarp:)` and forwards them to `RendererPipelineCache`
/// on the main renderer queue.
actor CustomShaderCompiler {

    private static let shaderFormulaIncludeMarker = "#include \"../Formulas/FractalFormulas.h\""
    private static let maximumCachedLibraryCount = 8

    private static let shaderSections: (preamble: String, body: String) = {
        let source = EmbeddedMetalSources.shadersMetal
        guard let includeRange = source.range(of: shaderFormulaIncludeMarker) else {
            return (stripLocalIncludes(source), "")
        }

        let preamble = String(source[..<includeRange.lowerBound])
        var bodyStart = includeRange.upperBound
        if bodyStart < source.endIndex, source[bodyStart] == "\r" {
            bodyStart = source.index(after: bodyStart)
        }
        if bodyStart < source.endIndex, source[bodyStart] == "\n" {
            bodyStart = source.index(after: bodyStart)
        }
        let body = String(source[bodyStart...])
        return (stripLocalIncludes(preamble), stripLocalIncludes(body))
    }()

    private static let synthesizedSourcePrefix: String = {
        var pieces: [String] = []
        pieces.reserveCapacity(15)

        // Standard prelude. Header guards in metal_stdlib / simd already protect
        // against the duplicate include emitted later by Shaders.metal's preamble.
        pieces.append("#include <metal_stdlib>")
        pieces.append("#include <simd/simd.h>")
        pieces.append("using namespace metal;")

        // Shader macros + function constants must come before built-in formula
        // headers because those headers reference FORCE_INLINE and FC_* values.
        // Shared ABI enums must precede function-constant declarations, which
        // now refer to FCIndex* names instead of numeric literals.
        pieces.append(stripLocalIncludes(EmbeddedMetalSources.shaderTypesH))
        pieces.append(shaderSections.preamble)

        // Formula type declarations + helpers.
        pieces.append(stripLocalIncludes(EmbeddedMetalSources.fractalFormulaCommonH))

        return pieces.joined(separator: "\n\n")
    }()

    private static let strippedDispatchTemplate = stripLocalIncludes(EmbeddedMetalSources.fractalFormulasH)
    private static let synthesizedSourceSuffix = shaderSections.body

    enum Profile: Sendable { case full, fragment }
    private let profile: Profile
    private let device: MTLDevice
    private var libraryCache: [String: MTLLibrary] = [:]
    private struct Compilation {
        let id: UUID
        let task: Task<MTLLibrary, Error>
    }
    private var compilations: [String: Compilation] = [:]
    private let compileOverride: (@Sendable (String) async throws -> MTLLibrary)?
    /// Least-recently used key first. The cache is deliberately tiny, so an
    /// array keeps the policy straightforward without meaningful overhead.
    private var libraryCacheRecency: [String] = []

    struct Statistics: Sendable {
        var builds = 0
        var cacheHits = 0
        var coalescedRequests = 0
    }
    private(set) var statistics = Statistics()

    init(device: MTLDevice) {
        self.device = device
        self.profile = .full
        self.compileOverride = nil
    }

    init(device: MTLDevice, profile: Profile) {
        self.device = device
        self.profile = profile
        self.compileOverride = nil
    }

    /// Inject the compilation operation for deterministic lifecycle tests.
    init(device: MTLDevice, compile: @escaping @Sendable (String) async throws -> MTLLibrary) {
        self.device = device
        self.profile = .full
        self.compileOverride = compile
    }

    // MARK: - Public API

    /// Returns a compiled `MTLLibrary` for the given formula, building on cache miss.
    /// The library exposes the same fragment/compute/vertex entry points as the
    /// bundled `default.metallib` — function-constant specialization for `FI`/`RS`/etc.
    /// continues to work via `library.makeFunction(name:constantValues:)`.
    /// Stable cache key for an effect set (fractal + space warp). Distinct from a
    /// single formula's `sourceHash`, so old and combined entries never collide.
    /// The file name a custom atmosphere's compile errors are reported against.
    static let atmosphereUserSourceFileName = "atmosphere_effect.metal"

    static func combinedHash(fractal: EmbeddedFormula?, spaceWarp: EmbeddedFormula?, surface: EmbeddedFormula? = nil,
                             atmosphere: EmbeddedFormula? = nil) -> String {
        "f\(fractal?.shortHash ?? "0")w\(spaceWarp?.shortHash ?? "0")s0" + (surface.map { "u\($0.shortHash)" } ?? "")
            + (atmosphere.map { "a\($0.shortHash)" } ?? "")
    }

    /// Compile (or return cached) the combined library for an effect set.
    ///
    /// Compilation goes through Metal's **async** completion-handler API rather
    /// than the synchronous `makeLibrary(source:)`. The synchronous variant
    /// blocks the calling thread for the entire front-end + back-end compile,
    /// which for the large combined source (full Shaders.metal scaffolding + the
    /// embedded DE) can run for seconds on Apple Silicon. Inside this `actor`
    /// that thread is a Swift cooperative-pool thread; starving the pool on
    /// visionOS makes the app miss the compositor's frame deadline and the
    /// system kills it with no Swift trace. This bites precisely on a *fresh*
    /// custom-shader activation — e.g. opening a `.thresh`/`.threshfx` from
    /// Finder — because an already-active formula is a cache hit that never
    /// recompiles (which is why the currently-loaded scene appears to "work"
    /// while every other custom scene crashes on external load). The async API
    /// hands the work to Metal's own compile queue and suspends the actor,
    /// freeing the cooperative thread so frames keep flowing.
    func library(forFractal fractal: EmbeddedFormula?, spaceWarp: EmbeddedFormula?, surface: EmbeddedFormula? = nil,
                 atmosphere: EmbeddedFormula? = nil) async throws -> MTLLibrary {
        let key = Self.combinedHash(fractal: fractal, spaceWarp: spaceWarp, surface: surface, atmosphere: atmosphere)
        if let cached = libraryCache[key] {
            statistics.cacheHits += 1
            markLibraryRecentlyUsed(key)
            return cached
        }
        if let pending = compilations[key] {
            statistics.coalescedRequests += 1
            return try await pending.task.value
        }
        let source = try Self.synthesizeSource(fractal: fractal, spaceWarp: spaceWarp, profile: profile, surface: surface,
                                               atmosphere: atmosphere)
        let device = self.device
        let compileOverride = self.compileOverride
        let formulaName = fractal?.name ?? spaceWarp?.name ?? surface?.name ?? atmosphere?.name ?? "effect"
        let id = UUID()
        // An unstructured task is shared by all waiters. Cancelling a browse
        // prewarm must not cancel the same compile needed by scene activation.
        let task = Task<MTLLibrary, Error> {
            do {
                if let compileOverride { return try await compileOverride(source) }
                let options = MTLCompileOptions()
                options.mathMode = .fast
                return try await withCheckedThrowingContinuation { continuation in
                    device.makeLibrary(source: source, options: options) { library, error in
                        if let library {
                            continuation.resume(returning: library)
                        } else {
                            continuation.resume(throwing: error ?? CustomShaderCompilerError.metalCompileFailed(
                                formula: formulaName, detail: String(localized: "Metal returned no library and no error.")))
                        }
                    }
                }
            } catch let error as CustomShaderCompilerError {
                throw error
            } catch {
                throw CustomShaderCompilerError.metalCompileFailed(
                    formula: formulaName, detail: (error as NSError).localizedDescription)
            }
        }
        statistics.builds += 1
        compilations[key] = Compilation(id: id, task: task)
        do {
            let library = try await task.value
            // Force recompile can invalidate this request while Metal is running.
            // An old completion must not cache itself or remove a newer request.
            if compilations[key]?.id == id {
                compilations.removeValue(forKey: key)
                cacheLibrary(library, for: key)
            }
            return library
        } catch {
            if compilations[key]?.id == id { compilations.removeValue(forKey: key) }
            throw error
        }
    }

    /// Drop every cached library so the next `library(...)` call recompiles from
    /// source. Used by the debug "Force Recompile" action — re-activating a
    /// formula otherwise returns the cached `MTLLibrary` and never re-runs the
    /// Metal compiler.
    func evictAll() {
        compilations.removeAll()
        libraryCache.removeAll()
        libraryCacheRecency.removeAll()
    }

    /// Drop one cached library by its `combinedHash` key.
    func evict(combinedHash key: String) {
        compilations.removeValue(forKey: key)
        libraryCache.removeValue(forKey: key)
        libraryCacheRecency.removeAll { $0 == key }
    }

    private func cacheLibrary(_ library: MTLLibrary, for key: String) {
        libraryCache[key] = library
        markLibraryRecentlyUsed(key)
        while libraryCacheRecency.count > Self.maximumCachedLibraryCount {
            let evictedKey = libraryCacheRecency.removeFirst()
            libraryCache.removeValue(forKey: evictedKey)
        }
    }

    private func markLibraryRecentlyUsed(_ key: String) {
        libraryCacheRecency.removeAll { $0 == key }
        libraryCacheRecency.append(key)
    }

    // MARK: - Source synthesis

    /// Stitch the user's DE source into the bundled Metal sources to produce a
    /// self-contained string suitable for `device.makeLibrary(source:)`.
    /// Stitch the active effect SET into one self-contained Metal source. A custom
    /// fractal DE is injected at the dispatch markers; a custom space warp is
    /// injected at `// __CUSTOM_SPACE_WARP__`. Either may be nil (the corresponding
    /// markers keep their built-in defaults).
    static func synthesizeSource(fractal: EmbeddedFormula?, spaceWarp: EmbeddedFormula?, profile: Profile = .full, surface: EmbeddedFormula? = nil,
                                 atmosphere: EmbeddedFormula? = nil) throws -> String {
        // The pieces preceding the user's DE source come from ONE helper shared
        // with `fractalUserSourceStartLine`, so compile-log line mapping can
        // never drift from the actual layout.
        var pieces = piecesBeforeFractalSource(fractal: fractal, spaceWarp: spaceWarp)
        pieces.reserveCapacity(pieces.count + 4)

        // Custom fractal DE source — defines DE_<stem> + DE_<stem>_Dist.
        if let fractal {
            pieces.append(fractal.metalSource)
            pieces.append("// === End embedded fractal source ===")
        }

        // FractalFormulas.h: inject the custom dispatch arm only when a fractal is
        // present; otherwise the markers stay as comments (FractalTypeCustom → far).
        let dispatchH: String
        if let fractal {
            dispatchH = try injectCustomDispatch(Self.strippedDispatchTemplate, stem: fractal.functionStem, usesContext: fractal.shaderContract?.version == 2)
        } else {
            dispatchH = Self.strippedDispatchTemplate
        }
        pieces.append(dispatchH)

        // Render kernels + helpers (Shaders.metal body) — inject the space warp at
        // its marker when present (replaces the built-in Twist default).
        var suffix = Self.synthesizedSourceSuffix
        if let surface {
            try surface.validate()
            // A stable virtual filename gives the editor exact diagnostics even
            // when a custom fractal changes the number of preceding source lines.
            let injected = "#define THRESHOLD_CUSTOM_SURFACE_EFFECT 1\n#line 1 \"surface_effect.metal\"\n"
                + surface.metalSource + "\n#line 1 \"surface_dispatch.metal\"\n"
                + "FORCE_INLINE float3 customSurfaceEffect(SurfaceInput input, FormulaParams fp) { return Surface_\(surface.functionStem)(input, fp); }\n"
            suffix = suffix.replacingOccurrences(of: "// __CUSTOM_SURFACE_EFFECT__", with: injected)
        }
        if let atmosphere {
            try atmosphere.validate()
            let injected = "#define THRESHOLD_CUSTOM_ATMOSPHERE_EFFECT 1\n#line 1 \"\(Self.atmosphereUserSourceFileName)\"\n"
                + atmosphere.metalSource + "\n#line 1 \"atmosphere_dispatch.metal\"\n"
                + "FORCE_INLINE float3 customAtmosphereEffect(AtmosphereInput input, FormulaParams fp) { return Atmosphere_\(atmosphere.functionStem)(input, fp); }\n"
            suffix = suffix.replacingOccurrences(of: "// __CUSTOM_ATMOSPHERE_EFFECT__", with: injected)
        }
        if let spaceWarp {
            suffix = try injectCustomSpaceWarp(suffix, warpSource: spaceWarp.metalSource)
        }
        if profile == .fragment { pieces.append("#define THRESHOLD_FRAGMENT_ONLY 1") }
        pieces.append(suffix)

        let source = pieces.joined(separator: "\n\n")
        return softInlineExperiment ? source.replacingOccurrences(of: forcedInlineDefine, with: "#define FORCE_INLINE inline") : source
    }

    /// Experiment (THRESHOLD_SHADER_SOFT_INLINE=1): compile runtime shaders with
    /// plain `inline` helpers and leave inlining to Metal's optimizer. Forced
    /// inlining is most of the source-compile time; this measures what it buys
    /// in frame time. Off unless the variable is set.
    private static let forcedInlineDefine = "#define FORCE_INLINE inline __attribute__((always_inline))"
    private static let softInlineExperiment = ProcessInfo.processInfo.environment["THRESHOLD_SHADER_SOFT_INLINE"] == "1"

    /// Every synthesized piece that precedes the embedded fractal source, in
    /// exact emission order. `synthesizeSource` consumes this directly;
    /// `fractalUserSourceStartLine` derives line offsets from it.
    private static func piecesBeforeFractalSource(fractal: EmbeddedFormula?,
                                                  spaceWarp: EmbeddedFormula?) -> [String] {
        var pieces: [String] = []
        pieces.reserveCapacity(5)
        pieces.append("// === Custom effect shader (auto-synthesized at runtime) ===")
        if let fractal { pieces.append("// Fractal: \(fractal.id) — \(fractal.name) [\(fractal.shortHash)]") }
        if let spaceWarp { pieces.append("// Space warp: \(spaceWarp.id) — \(spaceWarp.name) [\(spaceWarp.shortHash)]") }
        pieces.append(Self.synthesizedSourcePrefix)
        pieces.append("namespace BundledFormulas {\n" + stripLocalIncludes(EmbeddedMetalSources.mandelboxH) + "\n}")
        if fractal?.shaderContract?.version == 2 { pieces.append("#define THRESHOLD_CONTEXT_FORMULA 1") }
        let modules = FormulaSourceModule.resolve(fractal?.shaderContract?.dependencies ?? FormulaSourceModule.allCases)
        for module in modules { pieces.append(stripLocalIncludes(module.source)) }
        if fractal?.shaderContract != nil { pieces.append("#define THRESHOLD_SELECTED_FORMULA 1") }
        if fractal?.isUserPrimitive == true { pieces.append("#define THRESHOLD_CUSTOM_PRIMITIVE 1") }
        if let fractal { pieces.append("// === Embedded fractal source — '\(fractal.id)' ===") }
        return pieces
    }

    /// The 1-based line in the synthesized source where `fractal.metalSource`
    /// begins. The editor records this at splice time and uses it to map Metal
    /// compile-log positions (`program_source:LINE:COL`) back to lines of the
    /// user's own source.
    static func fractalUserSourceStartLine(fractal: EmbeddedFormula,
                                           spaceWarp: EmbeddedFormula?) -> Int {
        let before = piecesBeforeFractalSource(fractal: fractal, spaceWarp: spaceWarp)
        // Pieces are joined with "\n\n": each prior piece contributes its own
        // line count plus one blank separator line.
        return before.reduce(1) { line, piece in
            line + lineCount(of: piece) + 1
        }
    }

    private static func lineCount(of text: String) -> Int {
        var count = 1
        for character in text where character == "\n" {
            count += 1
        }
        return count
    }

    /// Replace the `// __CUSTOM_SPACE_WARP__` marker with the plugin's warp source,
    /// preceded by `#define THRESHOLD_CUSTOM_SPACE_WARP` so the built-in default
    /// definitions (guarded by `#ifndef THRESHOLD_CUSTOM_SPACE_WARP`) are skipped —
    /// no duplicate-symbol collision.
    static func injectCustomSpaceWarp(_ src: String, warpSource: String) throws -> String {
        let marker = "// __CUSTOM_SPACE_WARP__"
        guard src.contains(marker) else { throw CustomShaderCompilerError.missingDispatchMarker(marker) }
        let replacement = """
        // __CUSTOM_SPACE_WARP__ (custom space warp injected)
        #define THRESHOLD_CUSTOM_SPACE_WARP
        // === Embedded space-warp source ===
        \(warpSource)
        // === End embedded space-warp source ===
        """
        return src.replacingOccurrences(of: marker, with: replacement)
    }

    /// Remove `#include "..."` and `#import "..."` directives that reference
    /// headers we've already concatenated into the source string. Angle-bracket
    /// system includes (`<metal_stdlib>`, `<simd/simd.h>`) are kept.
    /// Whitespace-tolerant: `#  include "x.h"` is valid C, so the exact-prefix
    /// strip used to let it through to `makeLibrary` (where it failed to
    /// resolve). Mirrors `EmbeddedFormula.isIncludeOrImportDirective`.
    static func stripLocalIncludes(_ src: String) -> String {
        var out: [Substring] = []
        out.reserveCapacity(src.count / 40 + 1)
        for line in src.split(separator: "\n", omittingEmptySubsequences: false) {
            if isLocalIncludeDirective(line) { continue }
            out.append(line)
        }
        return out.joined(separator: "\n")
    }

    /// Line is a `#include "…"` / `#import "…"` directive (whitespace-tolerant,
    /// quoted form only — the angle-bracket system form is kept).
    private static func isLocalIncludeDirective(_ line: some StringProtocol) -> Bool {
        var t = line.drop(while: { $0 == " " || $0 == "\t" })
        guard t.first == "#" else { return false }
        t = t.dropFirst().drop(while: { $0 == " " || $0 == "\t" })
        for directive in ["include", "import"] where t.hasPrefix(directive) {
            let rest = t.dropFirst(directive.count).drop(while: { $0 == " " || $0 == "\t" })
            if rest.first == "\"" { return true }
        }
        return false
    }

    /// Inject `case FractalTypeCustom: return DE_<stem>...` arms into both
    /// dispatch switches by replacing the `// __CUSTOM_DISPATCH_*__` markers
    /// embedded in `FractalFormulas.h`.
    static func injectCustomDispatch(_ src: String, stem: String, usesContext: Bool = false) throws -> String {
        let distMarker  = "// __CUSTOM_DISPATCH_DIST__"
        let orbitMarker = "// __CUSTOM_DISPATCH_ORBIT__"

        guard src.contains(distMarker)  else { throw CustomShaderCompilerError.missingDispatchMarker(distMarker) }
        guard src.contains(orbitMarker) else { throw CustomShaderCompilerError.missingDispatchMarker(orbitMarker) }

        let contextArgument = usesContext ? ", context" : ""
        let distArm = """
            case FractalTypeCustom:
                return DE_\(stem)_Dist(pos, fp, fp.rotMatrix1, iterations\(contextArgument));
        """
        let orbitArm = """
            case FractalTypeCustom:
                return DE_\(stem)(pos, fp, fp.rotMatrix1, iterations, colorIterations, orbit\(contextArgument));
        """

        return src
            .replacingOccurrences(of: distMarker,  with: distArm)
            .replacingOccurrences(of: orbitMarker, with: orbitArm)
    }
}


/// Shared activation transaction for flat and spatial renderers. Compilation
/// and pipeline preparation complete before one atomic publication. A superseded
/// or cancelled request leaves the previous complete binding intact.
final class CustomShaderSession: @unchecked Sendable {
    struct Activation: Sendable {
        let binding: SceneShaderBinding?
        let changed: Bool
    }
    typealias PipelinePreparer = @Sendable (MTLLibrary, String) async throws -> MTLRenderPipelineState

    private let lock = NSLock()
    private var binding: SceneShaderBinding?
    private var cachedCompiler: CustomShaderCompiler?
    private var generation: UInt64 = 0

    init(compiler: CustomShaderCompiler? = nil) { cachedCompiler = compiler }

    func snapshot() -> (library: MTLLibrary?, hash: String?, pipeline: MTLRenderPipelineState?) {
        lock.lock(); defer { lock.unlock() }
        return (binding?.library, binding?.hash, binding?.pipeline)
    }

    func compiler(for device: MTLDevice) -> CustomShaderCompiler {
        lock.lock(); defer { lock.unlock() }
        if let cachedCompiler { return cachedCompiler }
        let compiler = CustomShaderCompiler(device: device, profile: .fragment)
        cachedCompiler = compiler
        return compiler
    }

    private func begin() -> UInt64 {
        lock.lock(); defer { lock.unlock() }
        generation &+= 1
        return generation
    }

    private func publish(_ prepared: SceneShaderBinding?, generation expected: UInt64) throws {
        lock.lock(); defer { lock.unlock() }
        guard generation == expected else { throw CancellationError() }
        binding = prepared
    }

    private func effects(_ formula: EmbeddedFormula?) -> (fractal: EmbeddedFormula?, warp: EmbeddedFormula?) {
        formula?.effectKind == .spaceWarp ? (nil, formula) : (formula, nil)
    }

    func prepare(_ formula: EmbeddedFormula?, surfaceEffect: SurfaceEffectConfig = .standard,
                 device: MTLDevice, force: Bool = false,
                 pipeline: PipelinePreparer) async throws -> Activation {
        let ticket = begin()
        let current = snapshot()
        guard formula != nil || surfaceEffect.needsCustomLibrary else {
            try publish(nil, generation: ticket)
            return Activation(binding: nil, changed: current.library != nil)
        }
        let (fractal, warp) = effects(formula)
        let hash = CustomShaderCompiler.combinedHash(fractal: fractal, spaceWarp: warp, surface: surfaceEffect.customEffect, atmosphere: surfaceEffect.customAtmosphere)
        if !force, current.hash == hash, let library = current.library, let pipeline = current.pipeline {
            return Activation(binding: SceneShaderBinding(library: library, hash: hash, pipeline: pipeline,
                              formula: formula, surfaceEffect: surfaceEffect), changed: false)
        }
        let library = try await compiler(for: device).library(forFractal: fractal, spaceWarp: warp, surface: surfaceEffect.customEffect, atmosphere: surfaceEffect.customAtmosphere)
        let prepared = SceneShaderBinding(library: library, hash: hash,
            pipeline: try await pipeline(library, hash), formula: formula, surfaceEffect: surfaceEffect)
        try Task.checkCancellation()
        try publish(prepared, generation: ticket)
        return Activation(binding: prepared, changed: true)
    }

    /// Warm the same compiler/cache without changing the active binding. Native
    /// builders choose whether prewarming includes their generic pipeline.
    func prewarm(_ formula: EmbeddedFormula, surfaceEffect: SurfaceEffectConfig = .standard,
                 device: MTLDevice, pipeline: PipelinePreparer? = nil) async throws {
        let (fractal, warp) = effects(formula)
        let library = try await compiler(for: device).library(forFractal: fractal, spaceWarp: warp, surface: surfaceEffect.customEffect, atmosphere: surfaceEffect.customAtmosphere)
        if let pipeline {
            _ = try await pipeline(library, CustomShaderCompiler.combinedHash(
                fractal: fractal, spaceWarp: warp, surface: surfaceEffect.customEffect, atmosphere: surfaceEffect.customAtmosphere))
        }
    }
}
