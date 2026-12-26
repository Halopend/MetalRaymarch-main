import Metal
import simd

/// Builds each picture on the ones before it. Every frame looks through a slightly different part of each pixel. While
/// nothing changes the frames are averaged, which smooths edges, and after `enough` of them the picture is kept. When
/// something moves, each pixel is looked up where it was in the last picture, and held to the colours around it now.
struct FrameSmoothing {
    /// Everything the finished picture depends on, but for the part of the pixel looked through.
    struct Key: Equatable { let source: String, arena: [Float], look: [SIMD4<Float>], options: [Float], view: EyeView }
    /// The last picture, and the view it was seen from. It brings its own size: a headset's may change with the gaze.
    private struct Past { let picture: MTLBuffer, edges: MTLBuffer, view: EyeView }
    private struct Numbers { var eye: SIMD4<Float>, right: SIMD4<Float>, up: SIMD4<Float>, forward: SIMD4<Float>, size: SIMD2<UInt32>, keep: Float, isStill: UInt32 }

    static let enough: Float = 64
    /// How many frames count while something moves: more is smoother, and slower to follow.
    private static let moving: Float = 6
    private var key: Key?, past: Past?, spare: MTLBuffer?, turn = 0, samples: Float = 0, isStill = false
    private(set) var isSettled = false
    private(set) var picture: MTLBuffer!

    /// The view to draw next.
    mutating func aim(_ next: Key) -> EyeView {
        isStill = next == key; isSettled = isStill && samples >= Self.enough
        if !isSettled { turn = turn % 64 + 1 }
        key = next
        func part(_ base: Int) -> Float { var i = turn, f: Float = 1, r: Float = 0; while i > 0 { f /= Float(base); r += f * Float(i % base); i /= base }; return r - 0.5 }
        return next.view.shifted(by: SIMD2(part(2), part(3)))
    }

    /// Adds the picture just drawn. `edges` are those of the view asked for, not of the shifted one.
    mutating func add(_ drawn: MTLBuffer, records: MTLBuffer, edges: MTLBuffer, frame: inout Frame, pipeline: MTLComputePipelineState, device: MTLDevice, to encoder: MTLComputeCommandEncoder) {
        guard !isSettled, let view = key?.view else { return }
        let count = view.width * view.height
        if picture?.length != count * 4 { picture = device.makeBuffer(length: count * 4, options: .storageModeShared) }
        let next = spare?.length == count * 8 ? spare! : device.makeBuffer(length: count * 8, options: .storageModePrivate)!
        let from = past?.view ?? view, held = past == nil ? 0 : isStill ? samples : min(samples, Self.moving)
        var numbers = Numbers(eye: SIMD4(from.eye, 0), right: SIMD4(from.right, 0), up: SIMD4(from.up, 0), forward: SIMD4(from.forward, 0),
                              size: SIMD2(UInt32(from.width), UInt32(from.height)), keep: held / (held + 1), isStill: isStill ? 1 : 0)
        encoder.setComputePipelineState(pipeline)
        encoder.setBytes(&frame, length: MemoryLayout<Frame>.stride, index: 0); encoder.setBytes(&numbers, length: MemoryLayout<Numbers>.stride, index: 1)
        for (i, buffer) in [drawn, records, past?.picture ?? next, next, picture!, edges, past?.edges ?? edges].enumerated() { encoder.setBuffer(buffer, offset: 0, index: i + 2) }
        encoder.dispatchThreads(MTLSize(width: view.width, height: view.height, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        spare = past?.picture; past = Past(picture: next, edges: edges, view: view); samples = held + 1
    }

    static let source = """
    struct Past { float4 eye, right, up, forward; uint2 size; float keep; uint isStill; };
    // Where `x` falls among `n` pixels' edges, in pixels. They only grow, or only shrink.
    static float placeAmong(device const float* edges, uint n, float x) {
        const bool grows = edges[n] > edges[0]; uint a = 0, b = n;
        while (b - a > 1) { const uint m = (a + b) / 2; if ((edges[m] <= x) == grows) a = m; else b = m; }
        return float(a) + (x - edges[a]) / (edges[a + 1] - edges[a]);
    }
    kernel void smoothFrame(constant Frame& f [[buffer(0)]], constant Past& past [[buffer(1)]], device const uchar4* drawn [[buffer(2)]], device const Record* records [[buffer(3)]],
                            device const half4* before [[buffer(4)]], device half4* after [[buffer(5)]], device uchar4* out [[buffer(6)]],
                            device const float* edges [[buffer(7)]], device const float* pastEdges [[buffer(8)]], uint2 id [[thread_position_in_grid]]) {
        const uint i = id.y * f.size.x + id.x; const float3 now = float3(drawn[i].rgb) / 255.0f; float3 c = now;
        if (past.keep > 0 && past.isStill) c = mix(now, float3(before[i].rgb), past.keep);
        else if (past.keep > 0) {
            // The colours around it, and the nearest thing there: an edge moves with what is in front.
            float3 low = now, high = now; float t = 1e9f;
            for (int y = -1; y <= 1; ++y) for (int x = -1; x <= 1; ++x) {
                const uint2 at = uint2(clamp(int2(id) + int2(x, y), int2(0), int2(f.size) - 1)); const uint j = at.y * f.size.x + at.x;
                const float3 n = float3(drawn[j].rgb) / 255.0f; low = min(low, n); high = max(high, n); if (records[j].owner != kNothing) t = min(t, records[j].t);
            }
            device const float* rows = edges + f.size.x + 1;
            const float3 rd = normalize(f.forward.xyz + 0.5f * (edges[id.x] + edges[id.x + 1]) * f.right.xyz + 0.5f * (rows[id.y] + rows[id.y + 1]) * f.up.xyz);
            const float3 v = f.eye.xyz + min(t, f.far) * rd - past.eye.xyz; const float ahead = dot(v, past.forward.xyz);
            if (ahead > 0) {
                const float2 at = float2(placeAmong(pastEdges, past.size.x, dot(v, past.right.xyz) / ahead), placeAmong(pastEdges + past.size.x + 1, past.size.y, dot(v, past.up.xyz) / ahead));
                if (all(at >= 0.0f) && all(at <= float2(past.size))) {
                    const float2 q = clamp(at - 0.5f, 0.0f, float2(past.size - 1)), w = fract(q); const uint2 a = uint2(q), b = min(a + 1, past.size - 1);
                    #define BEFORE(X, Y) float3(before[(Y) * past.size.x + (X)].rgb)
                    const float3 was = mix(mix(BEFORE(a.x, a.y), BEFORE(b.x, a.y), w.x), mix(BEFORE(a.x, b.y), BEFORE(b.x, b.y), w.x), w.y);
                    c = mix(now, clamp(was, low, high), past.keep);
                }
            }
        }
        after[i] = half4(half3(c), 1); out[i] = uchar4(uchar3(saturate(c) * 255.0f + 0.5f), 255);
    }
    """
}

public extension EyeView {
    /// The same view through another part of each pixel, by a share of that pixel.
    func shifted(by part: SIMD2<Float>) -> EyeView {
        func moved(_ edges: [Float], _ part: Float) -> [Float] {
            edges.indices.map { i in let j = min(i, edges.count - 2); return edges[i] + part * (edges[j + 1] - edges[j]) }
        }
        var view = self; view.columns = moved(columns, part.x); view.rows = moved(rows, part.y); return view
    }
}
