import Metal
import simd

/// What one eye sees: where it is, and where the edges of its columns and rows of pixels look.
/// On a flat screen they are evenly spaced. A headset spaces them wider away from where the wearer looks.
public struct EyeView: Sendable, Equatable {
    public var eye: SIMD3<Float>, right: SIMD3<Float>, up: SIMD3<Float>, forward: SIMD3<Float>
    /// Left to right: how far sideways each edge is, one unit ahead of the eye. One more than there are columns.
    public var columns: [Float]
    /// Top to bottom: how far up each edge is, one unit ahead of the eye.
    public var rows: [Float]
    /// The middle of the room kept clear. The same for both eyes, or each would see its edge elsewhere.
    public var viewer: SIMD3<Float>
    /// Nothing further than this is drawn.
    public var far: Float
    /// How many of the scene's units one unit of the display's depth is.
    public var unit: Float = 1
    /// The two numbers of the projection that make a depth from a distance.
    public var depths = SIMD2<Float>()
    /// For a view drawn with fewer pixels than its display has: which drawn column and row each of the display's own
    /// falls in, and where in it. Empty when they are the same.
    public var shownColumns: [Float] = [], shownRows: [Float] = []
    public var width: Int { columns.count - 1 }
    public var height: Int { rows.count - 1 }

    public init(eye: SIMD3<Float>, right: SIMD3<Float>, up: SIMD3<Float>, forward: SIMD3<Float>, columns: [Float], rows: [Float], far: Float = 200) {
        self.eye = eye; viewer = eye; self.right = right; self.up = up; self.forward = forward; self.columns = columns; self.rows = rows; self.far = far
    }

    /// A camera's view, with even pixels.
    public init(_ camera: Camera, width: Int, height: Int) {
        let forward = simd_normalize(camera.target - camera.eye), right = simd_normalize(simd_cross(forward, SIMD3(0, 1, 0)))
        let pixel = 2 * tan(camera.fieldOfView / 2) / Float(height)
        self.init(eye: camera.eye, right: right, up: simd_cross(right, forward), forward: forward,
                  columns: (0...width).map { (Float($0) - 0.5 * Float(width)) * pixel }, rows: (0...height).map { (0.5 * Float(height) - Float($0)) * pixel }, far: camera.far)
    }

    /// A headset's view. `sceneFromEye` turns the eye's space (x right, y up, looking along -z) into the scene's and may
    /// also resize it. `viewer` is the head. `projection` need not be centred. `rates` says how the display spaces its pixels: they are drawn at the
    /// size it stores them, so no pixel is made that is not kept. Without it they are even.
    public init(sceneFromEye: simd_float4x4, projection: simd_float4x4, width: Int, height: Int, viewer: SIMD3<Float>? = nil, rates: (any MTLRasterizationRateMap)? = nil, layer: Int = 0, far: Float = 200) {
        func axis(_ k: Int) -> SIMD3<Float> { let c = sceneFromEye[k]; return simd_normalize(SIMD3(c.x, c.y, c.z)) }
        let screen = rates.map { SIMD2(Float($0.screenSize.width), Float($0.screenSize.height)) } ?? SIMD2(Float(width), Float(height))
        // Sideways and upwards, each on its own: a rate map spaces columns and rows separately.
        func across(_ i: Int) -> Float { rates?.screenCoordinates(physicalCoordinates: MTLCoordinate2D(x: Float(i), y: 0), layer: layer).x ?? Float(i) }
        func down(_ i: Int) -> Float { rates?.screenCoordinates(physicalCoordinates: MTLCoordinate2D(x: 0, y: Float(i)), layer: layer).y ?? Float(i) }
        let at = sceneFromEye[3], ahead = sceneFromEye[2]
        self.init(eye: SIMD3(at.x, at.y, at.z), right: axis(0), up: axis(1), forward: -axis(2),
                  columns: (0...width).map { (2 * across($0) / screen.x - 1 + projection[2].x) / projection[0].x },
                  rows: (0...height).map { (1 - 2 * down($0) / screen.y + projection[2].y) / projection[1].y }, far: far)
        unit = simd_length(SIMD3(ahead.x, ahead.y, ahead.z)); depths = SIMD2(projection[2].z, projection[3].z)
        if let viewer { self.viewer = viewer }
    }

    /// The same view with fewer, larger pixels away from where the wearer looks: neighbouring columns, and rows, are drawn as
    /// one. Inside `sharp`, an angle from the middle of the gaze in radians, nothing changes. Beyond it pixels may grow by
    /// `growth` of the finest one for each radian. The display's spacing is finest at the gaze, so it says where that is.
    public func foveated(sharp: Float = 0.2, growth: Float = 4) -> EyeView {
        func merged(_ edges: [Float]) -> (edges: [Float], shown: [Float]) {
            let sizes = zip(edges, edges.dropFirst()).map { abs($1 - $0) }, finest = sizes.min() ?? 0
            // The middle of the finest stretch. On an even display that is the middle of the display.
            let fine = sizes.indices.filter { sizes[$0] < 1.02 * finest }
            guard growth > 0, finest > 0, let a = fine.first, let b = fine.last else { return (edges, []) }
            let gaze = atan(0.5 * (edges[a] + edges[b + 1]))
            func wanted(_ i: Int) -> Float { finest * (1 + growth * max(abs(atan(0.5 * (edges[i] + edges[i + 1])) - gaze) - sharp, 0)) }
            // Outwards from the gaze, so that both sides are alike.
            let start = min(max((a + b) / 2, 0), sizes.count - 1)
            var cuts: Set<Int> = [0, sizes.count, start]
            var size: Float = 0, i = start
            while i < sizes.count { size += sizes[i]; if size + 0.5 * sizes[min(i + 1, sizes.count - 1)] > wanted(i) { cuts.insert(i + 1); size = 0 }; i += 1 }
            size = 0; i = start - 1
            while i >= 0 { size += sizes[i]; if size + 0.5 * sizes[max(i - 1, 0)] > wanted(i) { cuts.insert(i); size = 0 }; i -= 1 }
            let kept = cuts.sorted(); if kept.count == edges.count { return (edges, []) }
            var shown: [Float] = []; shown.reserveCapacity(sizes.count)
            for (k, (from, to)) in zip(kept, kept.dropFirst()).enumerated() { for j in from..<to { shown.append(Float(k) + (Float(j - from) + 0.5) / Float(to - from)) } }
            return (kept.map { edges[$0] }, shown)
        }
        let x = merged(columns), y = merged(rows)
        guard !x.shown.isEmpty || !y.shown.isEmpty else { return self }
        var view = self; view.columns = x.edges; view.rows = y.edges
        view.shownColumns = x.shown.isEmpty ? (0..<width).map { Float($0) + 0.5 } : x.shown; view.shownRows = y.shown.isEmpty ? (0..<height).map { Float($0) + 0.5 } : y.shown
        return view
    }
}
