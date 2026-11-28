// === MARCH GUIDE: frame-to-frame warm start for the viewport march ===
//
// What is carried between frames: for every 4×4-pixel cell, the shortest
// distance any of its rays covered through open space last frame
// (SceneResult.clearT — where a ray first came within the guide band of a
// surface). The
// fragment shader writes it with an atomic min into a small buffer; a compute
// pass reduces that into a min pyramid; the next frame reads it back and starts
// each ray there instead of at the camera.
//
// Why a pyramid: the previous frame vouches for points along ITS rays, which
// leave the previous camera position. Seen from the previous camera, a point at
// distance u on a current ray sits in a direction that differs from the current
// ray's by at most parallax/u, where parallax is how far the camera moved. The
// four cells around a lookup cover half a cell either side, so a level is
// trusted only for the part of the ray far enough out that this shift stays
// inside the covered cells; nearer than that a coarser level (wider cells) has
// to vouch first. The lookup walks coarse → fine, each level extending the
// distance the next finer one may build on. A still camera reads one level.
//
// The walk has to start somewhere: a few pixels per frame also evaluate the
// distance field at the camera itself. That is the radius of a ball around the
// previous camera position known to be empty, so a current ray is open at least
// until it leaves that ball, whichever way the camera moved.
//
// Why the previous frame's rays can vouch for rays between them: a ray's open
// stretch ends at the first sample that came within a band of any surface, and
// the band (SceneWithCache) is wider than two pixel footprints at that
// distance. Every sample before it therefore cleared a sphere that reaches past
// the neighbouring pixels' rays, so nothing thinner than a pixel can hide
// between the rays that wrote a cell.
//
// What it cannot know, and how that is contained:
//  - Geometry that changed between frames. The renderer only enables reads when
//    every uniform that shapes the distance field matches the previous frame
//    (MarchGuide.sameGeometry).
//  - A distance estimator that overestimates. A warm start that opens on a
//    surface pulls its cell's start back, frame after frame, until it no
//    longer does (SceneWithCache).

// Minimum of the four cells around `p` (level-L cell coordinates). Cells
// outside the pyramid are clamped onto it; kMarchGuideNoData stays the maximum,
// so an unwritten cell never lowers the result.
FORCE_INLINE uint marchGuideMin4(const device uint* guide, uint offset, uint2 side, float2 p)
{
    int2 base = int2(floor(p - 0.5f));
    int2 last = int2(side) - 1;
    uint2 a = uint2(clamp(base, int2(0), last));
    uint2 b = uint2(clamp(base + 1, int2(0), last));
    uint row0 = offset + a.y * side.x;
    uint row1 = offset + b.y * side.x;
    return min(min(guide[row0 + a.x], guide[row0 + b.x]), min(guide[row1 + a.x], guide[row1 + b.x]));
}

// Word offset of pyramid level L: level k is (side.x >> k) by (side.y >> k)
// cells, packed in order — the sum of side.x·side.y / 4^k for k < L.
FORCE_INLINE uint marchGuideLevelOffset(uint2 side, uint level)
{
    uint2 levelSide = side >> level;
    return (4u * (side.x * side.y - levelSide.x * levelSide.y)) / 3u;
}

// Distance along (cameraPos, rd) that the previous frame vouches is open, or -1
// when it vouches for nothing beyond `coldT` (the distance every ray may start
// at regardless). All positions and directions are model space.
FORCE_INLINE float marchGuideStartDistance(constant MarchGuideParams& guide, const device uint* cells,
                                           float3 cameraPos, float3 rd, float coldT)
{
    if (guide.readEnabled == 0) return -1.0f;

    // Where this ray's direction landed in the previous frame.
    float4 clip = guide.previousViewProjection * float4(rd, 0.0f);
    if (clip.w <= 1e-6f) return -1.0f;
    float2 ndc = clip.xy / clip.w;
    float2 cell0 = float2(fma(ndc.x, 0.5f, 0.5f), fma(ndc.y, -0.5f, 0.5f)) * guide.extentCells;

    // Level-0 cells of direction shift per unit of 1/distance.
    float parallax = distance(cameraPos, guide.previousCameraPosition);
    float shiftCells = parallax * guide.cellsPerRadian;
    // The four-cell lookup covers 0.5 cell either side; 0.125 of that is spent
    // on sub-pixel projection jitter between the two frames.
    const float kCoveredCells = 0.25f;
    // The bubble carve follows the camera, so surfaces near it move by up to
    // the same distance; the remainder is the ray-length change itself.
    float pullBack = 3.0f * parallax;

    const uint2 side = uint2(guide.sideX, guide.sideY);

    // Inside the empty ball around the previous camera every ray is open.
    float open = max(coldT, 1e-4f);
    uint ballBits = cells[guide.cameraClearanceOffset];
    if (ballBits != kMarchGuideNoData) open = max(open, as_type<float>(ballBits) - pullBack);

    // Coarsest level worth reading: the finest one already valid at that distance.
    float needScale = shiftCells / (kCoveredCells * open);
    int level = needScale <= 1.0f ? 0 : int(ceil(log2(needScale)));
    if (level >= int(guide.levelCount)) return -1.0f;

    for (; level >= 0; --level)
    {
        float scale = exp2(-float(level));
        // Past the distance already known open, this level's cells are too
        // narrow for the direction shift; finer levels are narrower still.
        if (shiftCells * scale > kCoveredCells * open) break;
        float2 p = cell0 * scale;
        float2 extent = guide.extentCells * scale;
        // Directions within the covered shift must have been on screen.
        if (any(p < kCoveredCells) || any(p > extent - kCoveredCells)) continue;
        uint bits = marchGuideMin4(cells, marchGuideLevelOffset(side, uint(level)), side >> uint(level), p);
        if (bits == kMarchGuideNoData) continue;
        open = max(open, as_type<float>(bits) - pullBack);
    }
    return open > coldT ? open : -1.0f;
}

// One pixel in every 256×256 samples the distance field at the camera.
FORCE_INLINE bool marchGuideSamplesCamera(float2 fragCoord)
{
    uint2 pixel = uint2(fragCoord);
    return (pixel.x & 255u) == 128u && (pixel.y & 255u) == 128u;
}

// Record this fragment's sample for the next frame.
FORCE_INLINE void marchGuideRecord(device atomic_uint* cells, constant MarchGuideParams& guide,
                                   float2 fragCoord, MarchGuideSample sample)
{
    uint2 cell = uint2(fragCoord) >> kMarchGuideCellShift;
    if (cell.x >= guide.sideX || cell.y >= guide.sideY) return;
    // Non-negative floats order the same as their bit patterns.
    uint bits = as_type<uint>(max(sample.clearT, 0.0f));
    atomic_fetch_min_explicit(&cells[cell.y * guide.sideX + cell.x], bits, memory_order_relaxed);
    if (sample.sampleCameraClearance) {
        uint ballBits = as_type<uint>(max(sample.cameraClearance, 0.0f));
        atomic_fetch_min_explicit(&cells[guide.cameraClearanceOffset], ballBits, memory_order_relaxed);
    }
}

#ifndef THRESHOLD_FRAGMENT_ONLY
// One pyramid reduction step: each destination cell takes the minimum of its
// 2×2 source cells. Unwritten cells (kMarchGuideNoData) stay the maximum.
kernel void marchGuideReduce(device uint* cells [[buffer(0)]],
                             constant MarchGuideReduceParams& params [[buffer(1)]],
                             uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= params.destinationSideX || gid.y >= params.destinationSideY) return;
    uint sourceSideX = params.destinationSideX * 2u;
    uint row0 = params.sourceOffset + (gid.y * 2u) * sourceSideX + gid.x * 2u;
    uint row1 = row0 + sourceSideX;
    uint value = min(min(cells[row0], cells[row0 + 1u]), min(cells[row1], cells[row1 + 1u]));
    cells[params.destinationOffset + gid.y * params.destinationSideX + gid.x] = value;
}
#endif
