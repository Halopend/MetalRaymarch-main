import Foundation
import Metal
import simd
import Synchronization

/// Compiles and caches the pipelines that draw custom Post Processing filters
/// (`.threshfx` effects of kind `filter`).
///
/// A filter defines one function:
///
///     // @param 0 "Levels" default=4 min=2 max=16 step=1
///     float3 Filter_Posterize(FilterInput input, FormulaParams fp) {
///         float levels = fp.params[0];
///         return floor(input.color * levels) / levels;
///     }
///
/// `FilterInput` holds this pixel's `color`, its `position` in display pixels,
/// the image's `resolution`, `time` in seconds, and `read(offset)` /
/// `luma(offset)` for a neighbour `offset` pixels away (clamped to the image).
/// `light` is the scene's spot light on screen: xy in the same pixels as
/// `position`, z its visibility (1 on screen, fading to 0 as it leaves the
/// image or goes behind the camera). A source with a `// @sky` line also gets
/// `sky(offset)`: 1 where that pixel's ray missed the fractal, read from the
/// scene's depth; without the line, or where depth cannot be read (Vision Pro),
/// `sky` is 0 and `light.z` is 0.
/// The layer's Amount blends the result over the input. Each filter compiles
/// into its own small library with its own full-screen vertex function, so it
/// never waits on, or invalidates, the scene's shaders.
final class CustomFilterPipelines: @unchecked Sendable {
    enum Layout: String, Sendable {
        /// Mac and iPhone: a 2D source sampled by texture coordinate.
        case mono
        /// Vision Pro: one array slice per eye, read inside the eye's region
        /// (StereoConvolutionFilter's bindings: region at 1, eye at 2).
        case stereo
    }

    /// What a filter may know about the scene behind the image this frame.
    struct Frame {
        /// x, y: the spot light in texture coordinates of the image (0...1,
        /// y down); z: its visibility; w unused.
        var light: SIMD4<Float> = .zero
        /// The scene's depth for `// @sky` filters; nil draws no sky.
        var depth: MTLTexture?
        /// Misses are written at depth ≈ 0 (reversed) rather than ≈ 1. The Mac
        /// and iPhone viewport (fragmentShaderMono) writes forward depth.
        var reversedDepth = false

        static var none: Frame { Frame() }

        /// The light's place on screen through `viewProjection`, faded as it
        /// leaves the image or nears the camera plane.
        static func light(_ position: SIMD3<Float>, viewProjection: simd_float4x4) -> SIMD4<Float> {
            let clip = viewProjection * SIMD4(position, 1)
            guard clip.w > 1e-4 else { return .zero }
            let ndc = SIMD2(clip.x, clip.y) / clip.w
            let uv = SIMD2(ndc.x * 0.5 + 0.5, 0.5 - ndc.y * 0.5)
            let outside = max(max(abs(uv.x - 0.5), abs(uv.y - 0.5)) - 0.5, 0)
            func smoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
                let t = min(max((x - a) / (b - a), 0), 1)
                return t * t * (3 - 2 * t)
            }
            let visibility = (1 - smoothstep(0, 0.35, outside)) * smoothstep(1e-4, 0.25, clip.w)
            return SIMD4(uv.x, uv.y, visibility, 0)
        }
    }

    /// Bound at fragment buffer 0: the parameters, Amount, time, the light and
    /// the sky flags (x: reversed depth, y: depth bound).
    struct Uniforms {
        var params: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
        var amount: Float
        var time: Float
        var padding: SIMD2<Float> = .zero
        var light: SIMD4<Float> = .zero
        var sky: SIMD4<Float> = .zero

        init(_ settings: CustomFilterSettings, time: Float, frame: Frame = .none) {
            var values = settings.values
            values += Array(repeating: 0, count: max(0, 16 - values.count))
            params = (SIMD4(values[0], values[1], values[2], values[3]),
                      SIMD4(values[4], values[5], values[6], values[7]),
                      SIMD4(values[8], values[9], values[10], values[11]),
                      SIMD4(values[12], values[13], values[14], values[15]))
            amount = settings.amount
            self.time = time
            // The light reaches every filter; sky() reads depth only where it
            // was bound (else 0, and a filter can still use the light).
            let readsSky = CustomFilterPipelines.readsSceneDepth(settings.effect) && frame.depth != nil
            light = frame.light
            sky = SIMD4(frame.reversedDepth ? 1 : 0, readsSky ? 1 : 0, 0, 0)
        }
    }

    /// The source asks for the scene's depth with a `// @sky` line. Remembered
    /// per source: a frame asks several times for every custom layer.
    static func readsSceneDepth(_ effect: EmbeddedFormula) -> Bool {
        let hash = effect.sourceHash
        if let known = skySources.withLock({ $0[hash] }) { return known }
        let reads = effect.metalSource.split(separator: "\n").contains {
            $0.trimmingCharacters(in: .whitespaces).split(separator: " ").prefix(2) == ["//", "@sky"]
        }
        skySources.withLock { cache in
            // Studio drafts each have their own hash; do not keep them all.
            if cache.count >= 64 { cache.removeAll(keepingCapacity: true) }
            cache[hash] = reads
        }
        return reads
    }

    private static let skySources = Mutex<[String: Bool]>([:])

    private let placeholder = Mutex<MTLTexture?>(nil)

    /// A 1×1 depth texture bound in place of the scene's when it cannot be
    /// read, so a `// @sky` pipeline always has its binding.
    func placeholderDepth(device: MTLDevice) -> MTLTexture? {
        placeholder.withLock { texture in
            if let texture { return texture }
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: 1, height: 1, mipmapped: false)
            descriptor.usage = [.shaderRead, .renderTarget]
            descriptor.storageMode = .private
            texture = device.makeTexture(descriptor: descriptor)
            return texture
        }
    }

    static let userSourceFileName = "filter_effect.metal"

    private struct Key: Hashable {
        let hash: String
        let format: MTLPixelFormat
    }

    private struct State {
        var ready: [Key: MTLRenderPipelineState] = [:]
        var building: Set<Key> = []
        /// A failed compile is not retried: the source has to change first.
        var failed: [Key: String] = [:]
    }

    let layout: Layout
    private let state = Mutex(State())

    init(layout: Layout) { self.layout = layout }

    /// The pipeline for `effect`, or nil while it compiles in the background
    /// (or when it failed to compile; see `failure(for:format:)`).
    func pipeline(for effect: EmbeddedFormula, device: MTLDevice, format: MTLPixelFormat) -> MTLRenderPipelineState? {
        let key = Key(hash: effect.sourceHash, format: format)
        var shouldBuild = false
        let ready = state.withLock { state -> MTLRenderPipelineState? in
            if let pipeline = state.ready[key] { return pipeline }
            if state.failed[key] == nil, !state.building.contains(key) {
                state.building.insert(key)
                shouldBuild = true
            }
            return nil
        }
        if shouldBuild {
            let layout = layout
            Task.detached(priority: .userInitiated) { [self] in
                let result = Result { try Self.build(effect, device: device, format: format, layout: layout) }
                state.withLock { state in
                    state.building.remove(key)
                    switch result {
                    case .success(let pipeline): state.ready[key] = pipeline
                    case .failure(let error): state.failed[key] = error.localizedDescription
                    }
                }
            }
        }
        return ready
    }

    func failure(for effect: EmbeddedFormula, format: MTLPixelFormat) -> String? {
        state.withLock { $0.failed[Key(hash: effect.sourceHash, format: format)] }
    }

    static func bind(_ pipeline: MTLRenderPipelineState, settings: CustomFilterSettings, time: Float,
                     frame: Frame = .none, placeholderDepth: MTLTexture? = nil,
                     to encoder: MTLRenderCommandEncoder) {
        var uniforms = Uniforms(settings, time: time, frame: frame)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        if readsSceneDepth(settings.effect), let depth = frame.depth ?? placeholderDepth {
            encoder.setFragmentTexture(depth, index: 1)
        }
    }

    /// Compiles `effect` into a pipeline; throws the compiler's log on failure.
    /// The Studio calls this with the draft to report errors on its lines.
    static func build(_ effect: EmbeddedFormula, device: MTLDevice, format: MTLPixelFormat,
                      layout: Layout) throws -> MTLRenderPipelineState {
        try effect.validate()
        guard effect.effectKind == .filter else {
            throw NSError(domain: "Threshold.Filter", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: String(localized: "Expected a filter effect.")])
        }
        let options = MTLCompileOptions()
        options.mathMode = .fast
        let library = try device.makeLibrary(source: source(for: effect, layout: layout), options: options)
        guard let vertex = library.makeFunction(name: "customFilterVertex"),
              let fragment = library.makeFunction(name: "customFilterFragment") else {
            throw NSError(domain: "Threshold.Filter", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Filter entry points missing"])
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "Filter \(effect.name)"
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = format
        return try device.makeRenderPipelineState(descriptor: descriptor)
    }

    static func source(for effect: EmbeddedFormula, layout: Layout) -> String {
        let stereo = layout == .stereo
        // Vision Pro's layers have no depth to read: sky() stays 0 there.
        let depth = !stereo && readsSceneDepth(effect)
        let sky = depth
            ? """
                depth2d<float> sceneDepth;
                uint reversedDepth;
                uint hasDepth;
                float sky(float2 offset) const {
                    if (hasDepth == 0u) return 0.0f;
                    constexpr sampler s(filter::nearest, address::clamp_to_edge);
                    float d = sceneDepth.sample(s, (position + offset) / resolution);
                    // A miss sits at the far value of its convention; accept
                    // either, since no hit lands that close to the far plane.
                    return (reversedDepth != 0u ? d <= 1e-6f : d >= 1.0f - 1e-5f) || d <= 1e-6f || d >= 1.0f - 1e-5f ? 1.0f : 0.0f;
                }
            """
            : """
                float sky(float2 offset) const { return 0.0f; }
            """
        let image = stereo
            ? """
                texture2d_array<float> image;
                uint eye;
                float2 lo;
                float2 hi;
                float3 read(float2 offset) const {
                    float2 p = clamp(position + offset, lo, hi);
                    return image.read(uint2(p), eye).rgb;
                }
            """
            : """
                texture2d<float> image;
                float3 read(float2 offset) const {
                    constexpr sampler s(filter::linear, address::clamp_to_edge);
                    return image.sample(s, (position + offset) / resolution).rgb;
                }
            """
        let fragment = stereo
            ? """
            fragment float4 customFilterFragment(CustomFilterVertexOut in [[stage_in]],
                                                 texture2d_array<float> source [[texture(0)]],
                                                 constant CustomFilterUniforms& u [[buffer(0)]],
                                                 constant uint4& region [[buffer(1)]],
                                                 constant uint& eye [[buffer(2)]]) {
                float2 lo = float2(region.xy) + 0.5f;
                float2 hi = lo + float2(region.zw) - 1.0f;
                float2 position = floor(in.position.xy) + 0.5f;
                float4 center = source.read(uint2(position), eye);
                FilterInput input = { position, float2(region.zw), u.time, center.rgb, float4(0.0f), source, eye, lo, hi };
                return float4(customFilterApply(input, u), center.a);
            }
            """
            : """
            fragment float4 customFilterFragment(CustomFilterVertexOut in [[stage_in]],
                                                 texture2d<float> source [[texture(0)]],\(depth ? "\n                                     depth2d<float> sceneDepth [[texture(1)]]," : "")
                                                 constant CustomFilterUniforms& u [[buffer(0)]]) {
                constexpr sampler s(filter::linear, address::clamp_to_edge);
                float2 resolution = float2(source.get_width(), source.get_height());
                float4 center = source.sample(s, in.texCoord);
                float4 light = float4(u.light.xy * resolution, u.light.zw);
                FilterInput input = { in.texCoord * resolution, resolution, u.time, center.rgb, light, source\(depth ? ", sceneDepth, uint(u.sky.x), uint(u.sky.y)" : "") };
                return float4(customFilterApply(input, u), 1.0f);
            }
            """
        return """
        #include <metal_stdlib>
        using namespace metal;
        #define FORCE_INLINE inline __attribute__((always_inline))

        struct FormulaParams { float params[16]; };
        struct CustomFilterUniforms { float params[16]; float amount; float time; float2 padding; float4 light; float4 sky; };

        struct FilterInput {
            float2 position;
            float2 resolution;
            float time;
            float3 color;
            float4 light;
        \(image)
        \(sky)
            float luma(float2 offset) const { return dot(read(offset), float3(0.2126f, 0.7152f, 0.0722f)); }
        };

        #line 1 "\(userSourceFileName)"
        \(effect.metalSource)
        #line 1 "filter_dispatch.metal"
        struct CustomFilterVertexOut { float4 position [[position]]; float2 texCoord; };

        vertex CustomFilterVertexOut customFilterVertex(uint vertexID [[vertex_id]]) {
            float2 p = float2(vertexID == 1 ? 3.0f : -1.0f, vertexID == 2 ? 3.0f : -1.0f);
            CustomFilterVertexOut out;
            out.position = float4(p, 0.0f, 1.0f);
            out.texCoord = float2((p.x + 1.0f) * 0.5f, (1.0f - p.y) * 0.5f);
            return out;
        }

        FORCE_INLINE float3 customFilterApply(FilterInput input, constant CustomFilterUniforms& u) {
            FormulaParams fp;
            for (int i = 0; i < 16; ++i) fp.params[i] = u.params[i];
            float3 result = Filter_\(effect.functionStem)(input, fp);
            return max(mix(input.color, result, saturate(u.amount)), float3(0.0f));
        }

        \(fragment)
        """
    }
}

/// Starting points for a new filter.
enum BundledFilterEffects {
    static let posterize = EmbeddedFormula(
        schemaVersion: 2, kind: .filter, id: "threshold.filter.posterize", name: "Posterize",
        category: "Filters",
        formulaDescription: "Rounds each colour channel to a few levels, like a screen print.",
        functionStem: "Posterize",
        metalSource: """
        // @param 0 "Levels" default=5 min=2 max=16 step=1
        // @param 1 "Gamma" default=0.8 min=0.3 max=2 step=0.01
        float3 Filter_Posterize(FilterInput input, FormulaParams fp) {
            float levels = max(fp.params[0], 2.0f) - 1.0f;
            float3 c = pow(saturate(input.color), float3(fp.params[1]));
            c = floor(c * levels + 0.5f) / levels;
            return pow(c, float3(1.0f / fp.params[1]));
        }
        """,
        params: [
            FormulaParamDescriptor(index: 0, name: "Levels", default: 5, min: 2, max: 16, step: 1),
            FormulaParamDescriptor(index: 1, name: "Gamma", default: 0.8, min: 0.3, max: 2, step: 0.01),
        ])

    static let chromaticAberration = EmbeddedFormula(
        schemaVersion: 2, kind: .filter, id: "threshold.filter.chromaticAberration", name: "Chromatic Aberration",
        category: "Filters",
        formulaDescription: "Shifts red and blue apart towards the edges of the image, like a cheap lens.",
        functionStem: "ChromaticAberration",
        metalSource: """
        // @param 0 "Spread" default=3 min=0 max=20 step=0.1
        float3 Filter_ChromaticAberration(FilterInput input, FormulaParams fp) {
            float2 fromCentre = input.position / input.resolution - 0.5f;
            float2 shift = fromCentre * 2.0f * fp.params[0];
            return float3(input.read(shift).r, input.color.g, input.read(-shift).b);
        }
        """,
        params: [FormulaParamDescriptor(index: 0, name: "Spread", default: 3, min: 0, max: 20, step: 0.1)])

    static let filmGrain = EmbeddedFormula(
        schemaVersion: 2, kind: .filter, id: "threshold.filter.filmGrain", name: "Film Grain",
        category: "Filters",
        formulaDescription: "Moving noise, stronger in the mid-tones.",
        functionStem: "FilmGrain",
        metalSource: """
        // @param 0 "Strength" default=0.08 min=0 max=0.5 step=0.005
        float3 Filter_FilmGrain(FilterInput input, FormulaParams fp) {
            float2 cell = floor(input.position) + floor(input.time * 24.0f) * float2(17.0f, 59.0f);
            float noise = fract(sin(dot(cell, float2(12.9898f, 78.233f))) * 43758.5453f) - 0.5f;
            float luma = input.luma(float2(0.0f));
            float midtones = 4.0f * luma * (1.0f - luma);
            return input.color + noise * fp.params[0] * (0.35f + midtones);
        }
        """,
        params: [FormulaParamDescriptor(index: 0, name: "Strength", default: 0.08, min: 0, max: 0.5, step: 0.005)])

    static let kaleidoscope = EmbeddedFormula(
        schemaVersion: 2, kind: .filter, id: LightingConfig.kaleidoscopeEffectID, name: "Kaleidoscope",
        category: "Filters",
        formulaDescription: "Folds the image into mirrored wedges around a centre, like a kaleidoscope. Put it first in the stack so the layers after it see the folded image.",
        functionStem: "Kaleidoscope",
        metalSource: """
        // @param 0 "Segments" default=6 min=3 max=12 step=1
        // @param 1 "Rotation" default=0 min=0 max=360 step=1
        // @param 2 "Spin" default=0 min=-90 max=90 step=0.5
        // @param 3 "Centre X" default=0.5 min=0 max=1 step=0.005
        // @param 4 "Centre Y" default=0.5 min=0 max=1 step=0.005
        float3 Filter_Kaleidoscope(FilterInput input, FormulaParams fp) {
            float segments = clamp(floor(fp.params[0] + 0.5f), 3.0f, 12.0f);
            float wedge = 6.28318531f / segments;
            float2 centre = float2(fp.params[3], fp.params[4]) * input.resolution;
            float2 d = input.position - centre;
            float radius = length(d);
            // Rotation in degrees, Spin in degrees per second.
            float turn = (fp.params[1] + fp.params[2] * input.time) * 0.0174532925f;
            float angle = atan2(d.y, d.x) - turn;
            angle -= wedge * floor(angle / wedge);
            angle = min(angle, wedge - angle);
            angle += turn;
            float2 p = centre + radius * float2(cos(angle), sin(angle));
            // Mirror at the image's edges instead of smearing the border.
            float2 span = 2.0f * input.resolution;
            p -= span * floor(p / span);
            p = input.resolution - abs(input.resolution - p);
            return input.read(p - input.position);
        }
        """,
        params: [
            FormulaParamDescriptor(index: 0, name: "Segments", default: 6, min: 3, max: 12, step: 1),
            FormulaParamDescriptor(index: 1, name: "Rotation", default: 0, min: 0, max: 360, step: 1),
            FormulaParamDescriptor(index: 2, name: "Spin", default: 0, min: -90, max: 90, step: 0.5),
            FormulaParamDescriptor(index: 3, name: "Centre X", default: 0.5, min: 0, max: 1, step: 0.005),
            FormulaParamDescriptor(index: 4, name: "Centre Y", default: 0.5, min: 0, max: 1, step: 0.005),
        ])

    static let godRays = EmbeddedFormula(
        schemaVersion: 2, kind: .filter, id: LightingConfig.godRaysEffectID, name: "God Rays",
        category: "Filters",
        formulaDescription: "Shafts of light from the spot light through the gaps in the fractal, marched toward the light on screen. Reads the scene's depth to find the sky; fades out as the light leaves the view. Mac and iPhone.",
        functionStem: "GodRays",
        metalSource: """
        // @sky
        // @param 0 "Intensity" default=1.2 min=0 max=3 step=0.01
        // @param 1 "Decay" default=0.95 min=0.85 max=1 step=0.001
        // @param 2 "Length" default=0.85 min=0.1 max=1 step=0.01
        // @param 3 "Taps" default=32 min=8 max=64 step=1
        // @param 4 "Tint Red" default=1 min=0 max=1 step=0.01
        // @param 5 "Tint Green" default=0.85 min=0 max=1 step=0.01
        // @param 6 "Tint Blue" default=0.6 min=0 max=1 step=0.01
        // @param 7 "Spread" default=1 min=0.1 max=2 step=0.01
        // @param 8 "Highlights" default=0.35 min=0 max=2 step=0.01
        // @param 9 "Show Sky Mask" default=0 min=0 max=1 step=1 bool
        float3 Filter_GodRays(FilterInput input, FormulaParams fp) {
            float visibility = input.light.z;
            if (fp.params[9] >= 0.5f) {
                // Debug view: sky in blue, the light as a red dot (dim when it
                // is fading out), the image underneath at a quarter.
                float dot = 1.0f - smoothstep(6.0f, 9.0f, length(input.position - input.light.xy));
                return input.color * 0.25f + float3(dot * max(visibility, 0.3f), 0.0f, input.sky(float2(0.0f)) * 0.6f);
            }
            if (visibility <= 0.001f) return input.color;
            int taps = int(clamp(fp.params[3], 4.0f, 64.0f));
            // March from this pixel part of the way toward the light. Every
            // pixel takes the same number of taps, so open sky reads evenly
            // and the fractal's silhouettes cut the shafts.
            float2 toLight = input.light.xy - input.position;
            float2 stepOffset = toLight * (clamp(fp.params[2], 0.0f, 1.0f) / float(taps));
            float3 tint = float3(fp.params[4], fp.params[5], fp.params[6]);
            float decay = clamp(fp.params[1], 0.0f, 1.0f);
            float highlights = max(fp.params[8], 0.0f);
            float weight = 1.0f;
            float3 sum = float3(0.0f);
            float2 offset = float2(0.0f);
            for (int i = 0; i < 64; ++i) {
                if (i >= taps) break;
                offset += stepOffset;
                float sky = input.sky(offset);
                float3 c = input.read(offset);
                // Open sky lets the light through; bright surfaces scatter some
                // too, so rays still show where the fractal fills the view.
                float bright = max(dot(c, float3(0.2126f, 0.7152f, 0.0722f)) - 0.5f, 0.0f);
                sum += (sky * (tint + c) + (1.0f - sky) * highlights * bright * (tint + c)) * weight;
                weight *= decay;
            }
            // Brightest beside the light, falling off over `Spread` screen heights.
            float apart = length(toLight) / (input.resolution.y * max(fp.params[7], 0.01f));
            float radial = 1.0f / (1.0f + apart * apart * 4.0f);
            return input.color + sum * (fp.params[0] * visibility * radial / float(taps));
        }
        """,
        params: [
            FormulaParamDescriptor(index: 0, name: "Intensity", default: 1.2, min: 0, max: 3, step: 0.01),
            FormulaParamDescriptor(index: 1, name: "Decay", default: 0.95, min: 0.85, max: 1, step: 0.001),
            FormulaParamDescriptor(index: 2, name: "Length", default: 0.85, min: 0.1, max: 1, step: 0.01),
            FormulaParamDescriptor(index: 3, name: "Taps", default: 32, min: 8, max: 64, step: 1),
            FormulaParamDescriptor(index: 4, name: "Tint Red", default: 1, min: 0, max: 1, step: 0.01),
            FormulaParamDescriptor(index: 5, name: "Tint Green", default: 0.85, min: 0, max: 1, step: 0.01),
            FormulaParamDescriptor(index: 6, name: "Tint Blue", default: 0.6, min: 0, max: 1, step: 0.01),
            FormulaParamDescriptor(index: 7, name: "Spread", default: 1, min: 0.1, max: 2, step: 0.01),
            FormulaParamDescriptor(index: 8, name: "Highlights", default: 0.35, min: 0, max: 2, step: 0.01),
            FormulaParamDescriptor(index: 9, name: "Show Sky Mask", default: 0, min: 0, max: 1, step: 1, isBool: true),
        ])

    static let all = [posterize, chromaticAberration, filmGrain, kaleidoscope, godRays]
    /// Filters whose parameters are routed controls (music, gestures, finder).
    static let routedEffects = [kaleidoscope, godRays]
}
