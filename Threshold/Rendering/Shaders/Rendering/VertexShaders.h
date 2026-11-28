// The raymarch rasterizes no scene geometry: it needs one fragment per pixel and
// that fragment's eye ray. One triangle, generated from the vertex id with no
// vertex buffer, covers the whole viewport: (-1,-1), (3,-1), (-1,3) in NDC, whose
// inside contains the [-1,1] square. (This replaced a 64x32 proxy ellipsoid drawn
// from the inside, which had to be inflated on deep zoom-out so the camera stayed
// inside it, and depth-clamped on zoom-in so its far wall stayed inside the far
// plane.)
//
// Depth: z = 0 with w = 1 lies inside the clip volume (0 <= z <= w) under either
// depth convention, so the triangle is never depth-clipped (no
// setDepthClipMode(.clamp), which Simulator does not support). Every raymarch
// entry point writes [[depth(any)]], so this z never reaches the depth test. On
// the reverse-Z compositor it is the far plane: every depth the fragment writes
// is >= it.
//
// Ray: for a pinhole projection (clip.w depends only on view-space z, which
// holds for every projection this app builds and for computeProjection),
// inverse(projection) * (ndc, z, 1) has xyz = ((ndc.x + cx)/sx, (ndc.y + cy)/sy,
// -1) whatever z is: the view-space direction through ndc, forward component
// fixed. It is linear in ndc, hence in screen position, so interpolating it
// without perspective is exact (w is 1 at all three vertices anyway). Rotated
// and scaled into model space by inverseModelViewMatrix it is the ray the old
// proxy gave as normalize(modelPos - cameraPos), without that subtraction: no
// cancellation when the camera sits far from the model origin. The projection's
// off-centre terms (per-eye asymmetry, the Mac's temporal jitter) ride along.
FORCE_INLINE ColorInOut makeVertexOutput(uint vertexID, constant Uniforms& uniforms) {
    const float2 ndc = float2(vertexID == 1 ? 3.0f : -1.0f, vertexID == 2 ? 3.0f : -1.0f);
    ColorInOut out;
    out.position = float4(ndc, 0.0f, 1.0f);
    const float3 viewDir = (uniforms.inverseProjectionMatrix * float4(ndc, 0.0f, 1.0f)).xyz;
    out.rayDir = (uniforms.inverseModelViewMatrix * float4(viewDir, 0.0f)).xyz;
    return out;
}

// Compositor (visionOS): drawn once, both eyes by vertex amplification.
vertex ColorInOut vertexShader(uint vertexID [[vertex_id]],
                               ushort ampId [[amplification_id]],
                               constant UniformsArray& uniformsArray [[buffer(BufferIndexUniforms)]]) {
    return makeVertexOutput(vertexID, uniformsArray.uniforms[ampId]);
}

// Single view (no vertex amplification, uses view 0): the Mac/iPad viewport,
// Quick Look, and the visionOS screenshot.
vertex ColorInOut screenshotVertexShader(uint vertexID [[vertex_id]],
                                         constant UniformsArray& uniformsArray [[buffer(BufferIndexUniforms)]]) {
    return makeVertexOutput(vertexID, uniformsArray.uniforms[0]);
}
