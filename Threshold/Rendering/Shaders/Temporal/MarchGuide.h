// === MARCH GUIDE: frame-to-frame warm start for the march ===
//
// The scheme is described for the Mac/iPad viewport first; what the visionOS
// compositor changes follows under "COMPOSITOR" below.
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
// ray's by at most parallax/u, where parallax is how far the camera moved. A
// lookup reads the cells around the direction (2×2 for a still camera, 3×3
// once it has moved), so a level is trusted only for the part of the ray far
// enough out that this shift stays inside the cells read; nearer than that a
// coarser level (wider cells) has to vouch first. How far a direction change
// moves a point on screen depends on where in the view it is, so the shift is
// sized per ray. The lookup walks coarse → fine, each level extending the
// distance the next finer one may build on. A still camera reads one level.
//
// The walk has to start somewhere: a few pixels per frame also evaluate the
// distance field at the camera itself. That is the radius of a ball around the
// previous camera position known to be empty, so a current ray is open at least
// until it leaves that ball, whichever way the camera moved.
//
// Why the previous frame's rays can vouch for rays between them: a ray's open
// stretch ends at the first sample that came within a band of any surface, and
// the band (MARCH GUIDE BAND in SceneRaymarch.h) is wider than two pixel
// footprints at that distance. Every sample before it therefore cleared a
// sphere that reaches past the neighbouring pixels' rays, so nothing thinner
// than a pixel can hide between the rays that wrote a cell. What the band adds
// beyond the two footprints is what a skipped point must still clear: the hit
// threshold, and the glow floor while glow is on.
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
// so an unwritten cell never lowers the result. With `holesPoison`, any
// unwritten cell among the four makes the result kMarchGuideNoData.
FORCE_INLINE uint marchGuideMin4(const device uint* guide, uint offset, uint2 side, float2 p,
                                 bool holesPoison = false)
{
    int2 base = int2(floor(p - 0.5f));
    int2 last = int2(side) - 1;
    uint2 a = uint2(clamp(base, int2(0), last));
    uint2 b = uint2(clamp(base + 1, int2(0), last));
    uint row0 = offset + a.y * side.x;
    uint row1 = offset + b.y * side.x;
    uint v00 = guide[row0 + a.x], v10 = guide[row0 + b.x], v01 = guide[row1 + a.x], v11 = guide[row1 + b.x];
    if (holesPoison && max(max(v00, v10), max(v01, v11)) == kMarchGuideNoData) return kMarchGuideNoData;
    return min(min(v00, v10), min(v01, v11));
}

// Minimum of the 3×3 cells centred on the cell that holds `p`: at least one
// whole cell either side, where the 2×2 read has half. Same clamping and hole
// rules as marchGuideMin4.
FORCE_INLINE uint marchGuideMin9(const device uint* guide, uint offset, uint2 side, float2 p,
                                 bool holesPoison = false)
{
    int2 centre = int2(floor(p));
    int2 last = int2(side) - 1;
    uint lowest = kMarchGuideNoData;
    uint highest = 0u;
    for (int dy = -1; dy <= 1; ++dy) {
        uint row = offset + uint(clamp(centre.y + dy, 0, last.y)) * side.x;
        for (int dx = -1; dx <= 1; ++dx) {
            uint value = guide[row + uint(clamp(centre.x + dx, 0, last.x))];
            lowest = min(lowest, value);
            highest = max(highest, value);
        }
    }
    return (holesPoison && highest == kMarchGuideNoData) ? kMarchGuideNoData : lowest;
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
// at regardless). All positions and directions are model space. `holesPoison`:
// a level is skipped where any of the four cells was not written (compositor).
FORCE_INLINE float marchGuideStartDistance(constant MarchGuideParams& guide, const device uint* cells,
                                           float3 cameraPos, float3 rd, float coldT,
                                           bool holesPoison = false)
{
    if (guide.readEnabled == 0) return -1.0f;

    // Where this ray's direction landed in the previous frame.
    float4 clip = guide.previousViewProjection * float4(rd, 0.0f);
    if (clip.w <= 1e-6f) return -1.0f;
    float2 ndc = clip.xy / clip.w;
    float2 cell0 = float2(fma(ndc.x, 0.5f, 0.5f), fma(ndc.y, -0.5f, 0.5f)) * guide.extentCells;

    float parallax = distance(cameraPos, guide.previousCameraPosition);
    // The four-cell lookup covers 0.5 cell either side; 0.125 of that is spent
    // on sub-pixel projection jitter between the two frames, 0.125 on the
    // distance to the nearest ray that recorded. A camera that moved reads 3×3
    // cells instead: a whole cell either side, so three times the shift fits
    // in a level and the walk can use cells three times finer.
    const bool moved = parallax > 0.0f;
    const float kCoveredCells = moved ? 0.75f : 0.25f;
    // The bubble carve follows the camera, so surfaces near it move by up to
    // the same distance; the remainder is the ray-length change itself.
    float pullBack = 3.0f * parallax;

    const uint2 side = uint2(guide.sideX, guide.sideY);

    // Inside the empty ball around the previous camera every ray is open.
    // A minimum denominator for the parallax calculation is not evidence
    // of open space. At deep zoom 1e-4 model units can span the entire view.
    float open = coldT;
    uint ballBits = cells[guide.cameraClearanceOffset];
    if (ballBits != kMarchGuideNoData) open = max(open, as_type<float>(ballBits) - pullBack);

    // Level-0 cells of direction shift per unit of 1/distance. A direction
    // change dθ moves a point at tangent radius r on screen by at most
    // (1 + r²)·dθ tangent units, so the ray's own radius sets the stretch
    // rather than the frustum corner. The directions a lookup has to cover lie
    // within its covered cells of this one; `reach` bounds that for any level
    // the walk can start at (twice the level picked from the unpadded radius).
    // Near the edge of a wide view the padded stretch stops being a small
    // correction, and the corner value, valid everywhere on screen, is used.
    float radius = length(fma(ndc, guide.tangentMap.xy, guide.tangentMap.zw));
    float stretch = fma(radius, radius, 1.0f);
    float cornerShift = parallax * guide.cellsPerRadian;
    float shiftCells = min(parallax * guide.cellsPerTangent * stretch, cornerShift);
    float covered = max(kCoveredCells * open, 1e-12f);
    float reach = 4.0f * max(shiftCells / covered, 1.0f) * kCoveredCells / guide.cellsPerTangent;
    float padded = fma(radius + reach, radius + reach, 1.0f);
    shiftCells = padded <= 2.0f * stretch ? min(parallax * guide.cellsPerTangent * padded, cornerShift) : cornerShift;

    // Coarsest level worth reading: the finest one already valid at that distance.
    float needScale = shiftCells / covered;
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
        uint levelOffset = marchGuideLevelOffset(side, uint(level));
        uint bits = moved ? marchGuideMin9(cells, levelOffset, side >> uint(level), p, holesPoison)
                          : marchGuideMin4(cells, levelOffset, side >> uint(level), p, holesPoison);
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

// === COMPOSITOR (visionOS: stereo, foveated) ===
//
// One guide per eye. Each eye is exactly the scheme above: its rays leave its
// own position and its safety bubble is centred there, so its claims are made
// from, and read back at, that eye's position. (A guide shared between the eyes
// would carry the eye separation as permanent parallax and never reach a fine
// level.) Both eyes' pyramids sit in the same buffer, cellsOffset apart.
//
// Cells are indexed by ray direction through the eye's view-projection, a grid
// over the logical view that does not move with gaze. Fragments are foveated
// physical pixels, so three things change:
//  - Spacing. Away from the fovea neighbouring rays are several logical pixels
//    apart. Each fragment measures its own spacing from screen derivatives of
//    its cell coordinate, and the guide band of its march is widened to two of
//    those spacings (guideFootprintPerDist), so the rays that record still
//    vouch for the gap between them.
//  - Coverage. A fragment wider than a cell writes every cell its footprint
//    touches, so a cell is unwritten only where nothing was rendered. For any
//    direction on screen, the fragment whose footprint contains it has then
//    written that direction's cell and lies within its own band of it. A
//    fragment too wide to write all its cells (kMarchGuideMaxSplat) raises the
//    eye's overflow word instead and the whole pyramid is ignored next frame.
//  - Holes. An unwritten cell means "not rendered", and nothing may be claimed
//    for it: it poisons the reduction and every lookup that touches it.
//
// Tracked hands move every frame, so the hand field is left out of the
// geometry comparison and handled per ray instead. What is recorded is kept
// true of the scene without hands, and each frame adds its own hands back: no
// ray records past a zone where a hand may have opened space, or warm-starts
// past one where a hand may have added surface (marchGuideHandLimits).

// Where the eye ray lands in this frame's grid (level-0 cell coordinates), and
// the clip-space w of its direction (positive for anything on screen).
FORCE_INLINE float3 marchGuideCell(constant MarchGuideEyeParams& eye, float3 rd)
{
    float4 clip = eye.viewProjection * float4(rd, 0.0f);
    float invW = 1.0f / max(clip.w, 1e-6f);
    float2 cell = float2(fma(clip.x * invW, 0.5f, 0.5f), fma(clip.y * invW, -0.5f, 0.5f))
                * float2(float(eye.guide.sideX), float(eye.guide.sideY));
    return float3(cell, clip.w);
}

// Distance at which the ray enters a ball: 0 when it starts inside,
// kMarchGuideOpen when it never does.
FORCE_INLINE float marchGuideBallEntry(float3 ro, float3 rd, float3 center, float radius)
{
    float3 oc = ro - center;
    float b = dot(oc, rd);
    float c = dot(oc, oc) - radius * radius;
    if (c <= 0.0f) return 0.0f;
    float disc = b * b - c;
    if (b >= 0.0f || disc <= 0.0f) return kMarchGuideOpen;
    return -b - sqrt(disc);
}

// Distances along the ray that bound what the guide may say while tracked hands
// shape the distance field: .x for what the ray reads (its warm start), .y for
// what it records. kMarchGuideOpen where there is no limit.
//
// The zones are derived from applyHandAttractionOne / applyForearmOne
// (FractalCommon.h); change them together. With d the field before the hand
// tail, r a radius and k a blend width:
//  - A carve (Repel ball, pocket, forearm capsule) is a smooth maximum with
//    -(dist - r). It only raises the field, so a warm start that the fractal
//    alone allows is still open. But a sample inside the carve may have
//    reported more room than the fractal alone leaves, and the hand will have
//    moved by the next frame: nothing is recorded past where the ray enters
//    r + k, outside which (d >= 0) the carve leaves the field untouched.
//  - The Attract ball is a smooth minimum with dist - r. It only lowers the
//    field, so what a ray records stays true of the fractal alone. But it
//    puts surface where the fractal alone is open: a warm start stops where
//    the ray enters r + 2k, grown until the blend is at least a guide band
//    clear (outside r + 2k + m the result is d itself or at least 0.75k + m).
FORCE_INLINE float2 marchGuideHandLimits(float3 ro, float3 rd, constant HandFieldParams& liveHand, float2 band)
{
    float2 limits = float2(kMarchGuideOpen);
    if (!FC_HAS_HANDFIELD_ON) return limits;
    HandFieldParams hand = bakedUniform_handField(liveHand);
    if (hand.enabled == 0) return limits;
    if (fabs(hand.strength) >= 0.001f) {
        float ballRadius = max(hand.radius * hand.shape.x, 1e-3f);
        float effectRadius = ballRadius * saturate(fabs(hand.strength));
        float blend = max(ballRadius * hand.shape.y, 1e-4f);
        // Past its own cull distance the hand tail returns the field untouched.
        float cull = 4.0f * hand.radius;
        const bool attract = hand.strength >= 0.0f;
        float readReach = 0.0f;
        float writeReach = 0.0f;
        if (attract) {
            readReach = min(effectRadius + 2.0f * blend, cull);
            if (hand.pocketEnabled != 0) {
                float pocketRadius = max(ballRadius * hand.shape.z, 1e-3f);
                writeReach = min(pocketRadius + max(pocketRadius * hand.shape.w, 1e-4f), cull);
            }
        } else {
            writeReach = min(effectRadius + blend, cull);
        }
        for (int side = 0; side < 2; ++side) {
            float4 palm = side == 0 ? hand.leftHand : hand.rightHand;
            if (!(palm.w > 0.5f)) continue;
            if (readReach > 0.0f) {
                // Radius R with 1.05·reach + max(0, band(|oc| + R) - 0.75k) = R.
                float grown = (1.05f * readReach + band.x + band.y * distance(ro, palm.xyz) - 0.75f * blend)
                            / max(1.0f - band.y, 0.5f);
                limits.x = min(limits.x, marchGuideBallEntry(ro, rd, palm.xyz, max(1.05f * readReach, grown)));
            }
            if (writeReach > 0.0f) {
                limits.y = min(limits.y, marchGuideBallEntry(ro, rd, palm.xyz, 1.05f * writeReach));
            }
        }
    }
    for (int arm = 0; arm < 2; ++arm) {
        float4 a = arm == 0 ? hand.leftForearmA : hand.rightForearmA;
        float4 b = arm == 0 ? hand.leftForearmB : hand.rightForearmB;
        if (!(a.w > 0.5f && b.w > 0.0f)) continue;
        // Three balls along the segment cover the capsule: every point of it is
        // within the capsule reach of the axis and a sixth of its length from a centre.
        float reach = 1.05f * (b.w + max(b.w * hand.shape.y, 1e-4f)) + distance(a.xyz, b.xyz) * (1.0f / 6.0f);
        for (int i = 0; i < 3; ++i) {
            float3 center = mix(a.xyz, b.xyz, (float(i) + 0.5f) * (1.0f / 3.0f));
            limits.y = min(limits.y, marchGuideBallEntry(ro, rd, center, reach));
        }
    }
    return limits;
}

// marchGuideStartDistance for one eye of the compositor.
FORCE_INLINE float marchGuideEyeStartDistance(constant MarchGuideEyeParams& eye, const device uint* cells,
                                              float3 cameraPos, float3 rd, float coldT)
{
    if (eye.guide.readEnabled == 0) return -1.0f;
    if (cells[eye.overflowOffset] != kMarchGuideNoData) return -1.0f;
    return marchGuideStartDistance(eye.guide, cells, cameraPos, rd, coldT, true);
}

// Record this fragment's sample for the next frame. `cell` is the fragment's
// place in the grid and `spacing` the distance to its neighbours there, per
// axis, both in level-0 cells.
FORCE_INLINE void marchGuideRecordFoveated(device atomic_uint* cells, constant MarchGuideEyeParams& eye,
                                           float2 cell, float2 spacing, MarchGuideSample sample)
{
    // 1.5 spacings touch at most floor(1.5·s) + 2 cells; also catches NaN.
    if (!(max(spacing.x, spacing.y) <= float(kMarchGuideMaxSplat - 2) / 1.5f)) {
        atomic_store_explicit(&cells[eye.overflowOffset], 0u, memory_order_relaxed);
        return;
    }
    // A fragment narrower than 3/8 of a cell writes only the cell it is in: the
    // fragment containing any direction is then within half a cell of it, which
    // is inside the four cells a lookup reads. A wider one writes everything
    // within 3/4 of its spacing either side. Half a spacing would tile exactly
    // if every fragment saw its own size; derivatives are shared by a 2×2
    // quad, and the extra quarter keeps neighbours overlapping where the rate
    // changes between quads.
    float2 reach = select(0.75f * spacing, float2(0.0f), spacing <= 0.375f);
    int2 last = int2(int(eye.guide.sideX), int(eye.guide.sideY)) - 1;
    int2 lo = clamp(int2(floor(cell - reach)), int2(0), last);
    int2 hi = clamp(int2(floor(cell + reach)), int2(0), last);
    // Non-negative floats order the same as their bit patterns.
    uint bits = as_type<uint>(max(sample.clearT, 0.0f));
    for (int y = lo.y; y <= hi.y; ++y) {
        for (int x = lo.x; x <= hi.x; ++x) {
            atomic_fetch_min_explicit(&cells[uint(y) * eye.guide.sideX + uint(x)], bits, memory_order_relaxed);
        }
    }
    if (sample.sampleCameraClearance) {
        uint ballBits = as_type<uint>(max(sample.cameraClearance, 0.0f));
        atomic_fetch_min_explicit(&cells[eye.guide.cameraClearanceOffset], ballBits, memory_order_relaxed);
    }
}

#ifndef THRESHOLD_FRAGMENT_ONLY
// One pyramid reduction step: each destination cell takes the minimum of its
// 2×2 source cells. Unwritten cells (kMarchGuideNoData) stay the maximum; with
// holesPoison one of them leaves the destination unwritten too.
kernel void marchGuideReduce(device uint* cells [[buffer(0)]],
                             constant MarchGuideReduceParams& params [[buffer(1)]],
                             uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= params.destinationSideX || gid.y >= params.destinationSideY) return;
    uint sourceSideX = params.destinationSideX * 2u;
    uint row0 = params.sourceOffset + (gid.y * 2u) * sourceSideX + gid.x * 2u;
    uint row1 = row0 + sourceSideX;
    uint v00 = cells[row0], v10 = cells[row0 + 1u], v01 = cells[row1], v11 = cells[row1 + 1u];
    uint value = min(min(v00, v10), min(v01, v11));
    if (params.holesPoison != 0u && max(max(v00, v10), max(v01, v11)) == kMarchGuideNoData) value = kMarchGuideNoData;
    cells[params.destinationOffset + gid.y * params.destinationSideX + gid.x] = value;
}

// Resets one pyramid's level 0 (destinationOffset, destinationSideX × Y) and its
// two trailing words (at sourceOffset) to "no data", ready for the next frame
// that writes it. Runs in the reduce's encoder, so no pass is opened for it.
kernel void marchGuideClear(device uint* cells [[buffer(0)]],
                            constant MarchGuideReduceParams& params [[buffer(1)]],
                            uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= params.destinationSideX || gid.y >= params.destinationSideY) return;
    cells[params.destinationOffset + gid.y * params.destinationSideX + gid.x] = kMarchGuideNoData;
    if (gid.x == 0u && gid.y == 0u) {
        cells[params.sourceOffset] = kMarchGuideNoData;
        cells[params.sourceOffset + 1u] = kMarchGuideNoData;
    }
}
#endif
