//
//  TiledRaymarchCompiler.swift
//  Threshold
//
//  Runtime compiler for scene-function formulas (formula shader contract 3).
//  Turns a user-supplied `sceneDE` into a compute pipeline that runs it through
//  the tiled, threadgroup-memory raymarcher in
//  `Shaders/Tiled/TiledRaymarcher.h`.
//
//  The engine half is embedded by Scripts/generate_metal_embeds.sh as
//  `EmbeddedMetalSources.tiledRaymarcherH`. The composed source is about 12 KB,
//  so a compile takes a fraction of the time the fragment renderer's
//  synthesized source does.
//

import Foundation
@preconcurrency import Metal
import simd

/// What the user supplies. Everything else is the engine's business.
struct RaymarchFunction: Hashable, Sendable {
    /// Metal source defining
    /// `float sceneDE(float3 p, constant float *params, int iterations, float time)`
    /// and, optionally,
    /// `float3 sceneColor(float3 p, float3 normal, constant float *params, float time)`.
    var source: String

    /// Radius of a sphere around the origin that contains the whole scene.
    var boundsRadius: Float = FormulaSceneFunctionOptions.defaultBoundsRadius

    /// Fraction of `sceneDE` that is safe to step. 1.0 for an exact SDF,
    /// lower for estimates that can overshoot.
    var stepScale: Float = FormulaSceneFunctionOptions.defaultStepScale
}

extension EmbeddedFormula {
    /// The engine input for a scene-function formula; nil for every other formula.
    var raymarchFunction: RaymarchFunction? {
        guard usesSceneFunctionContract else { return nil }
        let options = sceneFunctionOptions
        return RaymarchFunction(source: metalSource,
                                boundsRadius: options.boundsRadius,
                                stepScale: options.stepScale)
    }
}

enum TiledRaymarchError: LocalizedError {
    case markerMissing
    case missingSceneDE
    case notASceneFunction
    case compileFailed(String)
    case kernelMissing
    case tileTooLarge(supported: Int)

    var errorDescription: String? {
        switch self {
        case .markerMissing:
            return String(localized: "The tiled raymarcher template has no \(TiledRaymarchCompiler.marker) line. Verify the Generate Metal Embeds build phase.")
        case .missingSceneDE:
            return String(localized: "The function must define sceneDE(float3 p, constant float *params, int iterations, float time).")
        case .notASceneFunction:
            return String(localized: "The formula does not use the scene-function contract.")
        case .compileFailed(let log):
            return log
        case .kernelMissing:
            return "\(TiledRaymarchCompiler.kernelName) was not found in the compiled library."
        case .tileTooLarge(let supported):
            return "This GPU allows \(supported) threads per threadgroup for this kernel; \(TiledRaymarchCompiler.tileDim * TiledRaymarchCompiler.tileDim) are needed."
        }
    }
}

/// Compiles and caches tiled-raymarch pipelines.
///
/// Thread safety: compiles are requested from async activation tasks while the
/// render thread reads `cachedPipeline(for:)` synchronously every frame, so the
/// state sits behind a lock instead of an actor.
final class TiledRaymarchCompiler: @unchecked Sendable {
    static let tileDim = 8
    static let marker = "//@@USER_FUNCTION@@"
    static let kernelName = "rm_tiled_raymarch"
    /// Virtual file names given to the compiler with `#line`, so diagnostics in
    /// the user's code report the user's own line numbers and engine
    /// diagnostics are told apart from them.
    static let userSourceFileName = "scene_function.metal"
    static let engineSourceFileName = "tiled_engine.metal"

    private static let maximumCachedPipelineCount = 8
    /// Metal's synchronous compile calls block their thread; keep them off the
    /// Swift cooperative pool (see CustomShaderCompiler for what that costs).
    private static let compileQueue = DispatchQueue(label: "com.puppypower.threshold.tiled-raymarch.compile",
                                                    qos: .userInitiated)

    private struct Build {
        let id: UInt64
        let task: Task<MTLComputePipelineState, Error>
    }

    private struct State {
        var cache: [RaymarchFunction: MTLComputePipelineState] = [:]
        /// Least recently used first.
        var recency: [RaymarchFunction] = []
        var builds: [RaymarchFunction: Build] = [:]
        var nextBuildID: UInt64 = 0
    }

    private enum Lookup {
        case cached(MTLComputePipelineState)
        case building(Build, isOwner: Bool)
    }

    private let device: MTLDevice
    private let templateHead: String
    private let templateTail: String
    private let lock = NSLock()
    private var state = State()

    init(device: MTLDevice, template: String = EmbeddedMetalSources.tiledRaymarcherH) throws {
        guard let range = template.range(of: Self.marker) else {
            throw TiledRaymarchError.markerMissing
        }
        self.device = device
        self.templateHead = String(template[..<range.lowerBound])
        self.templateTail = String(template[range.upperBound...])
    }

    /// Full source that will be handed to the Metal compiler. Exposed for debugging.
    func composedSource(for function: RaymarchFunction) -> String {
        var defines = """
        #define RM_BOUNDS_RADIUS \(Self.literal(function.boundsRadius))
        #define RM_STEP_SCALE \(Self.literal(function.stepScale))

        """
        if Self.definesSceneColor(function.source) {
            defines += "#define RM_USER_COLOR 1\n"
        }
        return defines + templateHead
            + "\n#line 1 \"\(Self.userSourceFileName)\"\n" + function.source
            + "\n#line 1 \"\(Self.engineSourceFileName)\"\n" + templateTail
    }

    /// The pipeline for a function that has already been compiled, without
    /// waiting. Called from the render thread.
    func cachedPipeline(for function: RaymarchFunction) -> MTLComputePipelineState? {
        lock.withLock {
            guard let pipeline = state.cache[function] else { return nil }
            markRecentlyUsedLocked(function)
            return pipeline
        }
    }

    /// Compiles (or returns the cached) pipeline for a user function. Requests
    /// for a function that is already compiling share that compile.
    func pipeline(for function: RaymarchFunction) async throws -> MTLComputePipelineState {
        guard function.source.contains("sceneDE") else {
            throw TiledRaymarchError.missingSceneDE
        }
        let device = self.device
        let source = composedSource(for: function)

        let lookup: Lookup = lock.withLock {
            if let cached = state.cache[function] {
                markRecentlyUsedLocked(function)
                return .cached(cached)
            }
            if let build = state.builds[function] {
                return .building(build, isOwner: false)
            }
            state.nextBuildID &+= 1
            // Unstructured, so cancelling one waiter does not cancel the
            // compile another waiter needs.
            let build = Build(id: state.nextBuildID, task: Task {
                try await TiledRaymarchCompiler.compile(device: device, source: source)
            })
            state.builds[function] = build
            return .building(build, isOwner: true)
        }

        switch lookup {
        case .cached(let pipeline):
            return pipeline
        case .building(let build, let isOwner):
            do {
                let pipeline = try await build.task.value
                if isOwner { finish(build, for: function, pipeline: pipeline) }
                return pipeline
            } catch {
                if isOwner { finish(build, for: function, pipeline: nil) }
                throw error
            }
        }
    }

    /// Drops every cached pipeline; the next request compiles from source.
    func removeCachedPipelines() {
        lock.withLock {
            state.cache.removeAll()
            state.recency.removeAll()
            // A compile still running must not cache itself afterwards.
            state.builds.removeAll()
        }
    }

    /// Encodes one frame into `output`. `params` is the user's float buffer.
    /// Returns false when no compute encoder could be created.
    @discardableResult
    static func encode(_ pipeline: MTLComputePipelineState,
                       into commandBuffer: MTLCommandBuffer,
                       output: MTLTexture,
                       uniforms: TiledRaymarchUniforms,
                       params: [Float]) -> Bool {
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else { return false }
        encoder.label = "Tiled raymarch"
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(output, index: 0)

        var uniforms = uniforms
        encoder.setBytes(&uniforms, length: MemoryLayout<TiledRaymarchUniforms>.stride, index: 0)
        // The kernel always declares the buffer, so bind something even when
        // the function takes no parameters.
        let bound = params.count >= FormulaSceneFunctionOptions.parameterCount
            ? params
            : params + [Float](repeating: 0, count: FormulaSceneFunctionOptions.parameterCount - params.count)
        bound.withUnsafeBytes { bytes in
            if let base = bytes.baseAddress {
                encoder.setBytes(base, length: bytes.count, index: 1)
            }
        }

        // Must be dispatchThreadgroups with exactly tileDim x tileDim threads:
        // the kernel indexes shared memory by position in the tile.
        let tile = tileDim
        let groups = MTLSize(width: (output.width + tile - 1) / tile,
                             height: (output.height + tile - 1) / tile,
                             depth: 1)
        encoder.dispatchThreadgroups(groups,
                                     threadsPerThreadgroup: MTLSize(width: tile, height: tile, depth: 1))
        encoder.endEncoding()
        return true
    }

    // MARK: - Private

    private func markRecentlyUsedLocked(_ function: RaymarchFunction) {
        guard state.recency.last != function else { return }
        state.recency.removeAll { $0 == function }
        state.recency.append(function)
    }

    private func finish(_ build: Build, for function: RaymarchFunction, pipeline: MTLComputePipelineState?) {
        lock.withLock {
            // `removeCachedPipelines` or a newer build may have replaced this one.
            guard state.builds[function]?.id == build.id else { return }
            state.builds[function] = nil
            guard let pipeline else { return }
            state.cache[function] = pipeline
            markRecentlyUsedLocked(function)
            while state.recency.count > Self.maximumCachedPipelineCount {
                state.cache.removeValue(forKey: state.recency.removeFirst())
            }
        }
    }

    private static func compile(device: MTLDevice, source: String) async throws -> MTLComputePipelineState {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<MTLComputePipelineState, Error>) in
            compileQueue.async {
                do {
                    continuation.resume(returning: try TiledRaymarchCompiler.compileBlocking(device: device, source: source))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func compileBlocking(device: MTLDevice, source: String) throws -> MTLComputePipelineState {
        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: source, options: MTLCompileOptions())
        } catch {
            throw TiledRaymarchError.compileFailed((error as NSError).localizedDescription)
        }
        guard let kernel = library.makeFunction(name: kernelName) else {
            throw TiledRaymarchError.kernelMissing
        }

        let needed = tileDim * tileDim
        var pipeline = try makePipeline(device: device, kernel: kernel, promisesWholeExecutionWidths: true)
        guard pipeline.maxTotalThreadsPerThreadgroup >= needed else {
            throw TiledRaymarchError.tileTooLarge(supported: pipeline.maxTotalThreadsPerThreadgroup)
        }
        // The promise is only true when a tile is a whole number of execution
        // widths (it is on Apple GPUs, where the width is 32). Elsewhere build
        // without it instead of dispatching against a false promise.
        if pipeline.threadExecutionWidth <= 0 || needed % pipeline.threadExecutionWidth != 0 {
            pipeline = try makePipeline(device: device, kernel: kernel, promisesWholeExecutionWidths: false)
        }
        return pipeline
    }

    private static func makePipeline(device: MTLDevice, kernel: MTLFunction,
                                     promisesWholeExecutionWidths: Bool) throws -> MTLComputePipelineState {
        let descriptor = MTLComputePipelineDescriptor()
        descriptor.label = "Tiled raymarch"
        descriptor.computeFunction = kernel
        descriptor.threadGroupSizeIsMultipleOfThreadExecutionWidth = promisesWholeExecutionWidths
        return try device.makeComputePipelineState(descriptor: descriptor, options: [], reflection: nil)
    }

    /// True when the source defines the optional `sceneColor` hook. Comments
    /// are ignored, so quoting the contract in one does not switch it on.
    static func definesSceneColor(_ source: String) -> Bool {
        let comments = #"//[^\n]*|/\*[\s\S]*?\*/"#
        let code = source.replacingOccurrences(of: comments, with: " ", options: .regularExpression)
        return code.range(of: #"\bfloat3\s+sceneColor\s*\("#, options: .regularExpression) != nil
    }

    static func literal(_ value: Float) -> String {
        // Always a valid Metal float literal, e.g. "3.0f".
        var text = String(value.isFinite ? value : 1)
        if !text.contains(".") && !text.contains("e") { text += ".0" }
        return text + "f"
    }
}

// MARK: - Engine uniforms

/// Swift mirror of `CommonUniforms` in TiledRaymarcher.h: 41 four-byte fields
/// with no padding between them (164 bytes). Vectors are stored as three
/// scalars because `SIMD3<Float>` occupies 16 bytes and the shader uses
/// `packed_float3`. TiledRaymarchTests pins the layout.
struct TiledRaymarchUniforms {
    typealias Vector = (Float, Float, Float)

    var cameraPosition: Vector = (0, 0, 3)
    var pad0: Float = 0

    var cameraForward: Vector = (0, 0, -1)
    var pad1: Float = 0
    var cameraRight: Vector = (1, 0, 0)
    var pad2: Float = 0
    var cameraUp: Vector = (0, 1, 0)
    var pad3: Float = 0

    var lightPosition: Vector = (2, 1.5, 2)
    var pad4: Float = 0
    var lightColor: Vector = (1, 1, 1)
    var lightIntensity: Float = 1
    var ambientIntensity: Float = 0.25

    var maxIterations: Int32 = 8
    var maxSteps: Int32 = 128
    var minDistance: Float = 0.001
    var maxDistance: Float = 20
    var bailoutRadius: Float = 2

    var backgroundColor: Vector = (0, 0, 0)
    var colorScheme: Int32 = 0
    var enableShadows: Int32 = 1
    var enableAmbientOcclusion: Int32 = 1
    var shadowSoftness: Float = 16

    var time: Float = 0
    var tanHalfFov: Float = 0.57735026
    var aspectRatio: Float = 1
    var pad5: Float = 0
}

extension TiledRaymarchUniforms {
    /// Camera and march limits for one frame, from the matrices the fragment
    /// renderer uses. The march runs in model space, like the fragment march:
    /// the camera is `inverseModelView`'s origin and its columns are the
    /// camera's axes (scaled by the zoom, hence the normalization).
    ///
    /// - Parameters:
    ///   - outputHeight: height in pixels of the texture the kernel writes.
    ///   - boundsRadius: the function's bounding sphere, in model units.
    ///   - maxViewDistance: the fragment renderer's horizon, in model units.
    mutating func setCamera(projection: simd_float4x4,
                            inverseModelView: simd_float4x4,
                            outputHeight: Int,
                            boundsRadius: Float,
                            maxViewDistance: Float) {
        func xyz(_ v: SIMD4<Float>) -> SIMD3<Float> { SIMD3(v.x, v.y, v.z) }
        func unit(_ v: SIMD3<Float>, fallback: SIMD3<Float>) -> SIMD3<Float> {
            let length = simd_length(v)
            return length > 1e-12 && length.isFinite ? v / length : fallback
        }
        func triple(_ v: SIMD3<Float>) -> Vector { (v.x, v.y, v.z) }

        let position = xyz(inverseModelView.columns.3)
        cameraPosition = triple(position)
        cameraRight = triple(unit(xyz(inverseModelView.columns.0), fallback: SIMD3(1, 0, 0)))
        cameraUp = triple(unit(xyz(inverseModelView.columns.1), fallback: SIMD3(0, 1, 0)))
        // View space looks down -Z.
        cameraForward = triple(unit(-xyz(inverseModelView.columns.2), fallback: SIMD3(0, 0, -1)))

        let cotHalfFovY = abs(projection.columns.1.y)
        let cotHalfFovX = abs(projection.columns.0.x)
        if cotHalfFovY > 1e-5, cotHalfFovX > 1e-5 {
            tanHalfFov = 1 / cotHalfFovY
            aspectRatio = cotHalfFovY / cotHalfFovX
        }

        // Hit threshold: half a pixel footprint at the nearest the surface can
        // be, which is where the bounding sphere starts. Inside the sphere a
        // small fraction of its radius stands in for that distance.
        let distanceToOrigin = simd_length(position)
        let footprintPerDistance = 2 * tanHalfFov / Float(max(outputHeight, 1))
        let nearestSurface = max(distanceToOrigin - boundsRadius, 0.02 * boundsRadius)
        minDistance = max(0.5 * footprintPerDistance * nearestSurface, 1e-6)
        // Never end the march before the far side of the bounding sphere.
        maxDistance = max(maxViewDistance, distanceToOrigin + boundsRadius)
    }
}

// MARK: - Example user function

extension RaymarchFunction {
    /// The Mandelbulb, written against the user contract.
    /// params[0] = power.
    static let mandelbulb = RaymarchFunction(
        source: """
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

                z = rPow * r * float3(sin(theta) * cos(phi),
                                      sin(theta) * sin(phi),
                                      cos(theta)) + p;
            }
            r = length(z);
            return max(0.5 * log(max(r, 1e-5)) * r / dr, 1e-5);
        }
        """,
        boundsRadius: 1.5,
        stepScale: 0.95
    )
}
