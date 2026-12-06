FORCE_INLINE ColorInOut makeVertexOutput(Vertex in, constant Uniforms& uniforms) {
    constexpr float kProxyRadius = 100.0f;
    constexpr float kProxySafetyScale = 1.05f;

    ColorInOut out;

    // The proxy mesh is a radius-100 model-space ellipsoid. On deep zoom-out the
    // camera's model-space distance to the origin exceeds 100, the camera exits
    // the proxy, and the raymarch gets clipped to the sphere's silhouette.
    // Inflate the mesh so it always encloses camera + march horizon. modelPos is
    // only ever used as a point on the eye ray (rd = normalize(modelPos - cam)),
    // so uniform scaling never changes ray directions. Branch (not a blanket
    // multiply) so normal-zoom frames run the pre-existing arithmetic unchanged.
    float3 camModel = (uniforms.inverseModelViewMatrix * float4(0.0f, 0.0f, 0.0f, 1.0f)).xyz;
    float proxyInflate = (length(camModel) + uniforms.maxViewDistance) * (kProxySafetyScale / kProxyRadius);
    float3 proxyPos = in.position;
    if (proxyInflate > 1.0f) {
        proxyPos *= proxyInflate;
    }
    float4 position = float4(proxyPos, 1.0f);
    out.position = uniforms.projectionMatrix * (uniforms.modelViewMatrix * position);
    out.texCoord = in.texCoord;
    out.modelPos = proxyPos;

    return out;
}

// Compositor entry point. With the foveated upscale on, the pass targets a
// low-resolution texture without a rate map and the fragment stage derives
// every eye ray itself, so the proxy is replaced by one fullscreen triangle
// (the proxy's own vertices are still fetched, hence still bound, by stage_in).
vertex ColorInOut vertexShader(Vertex in [[stage_in]],
                               ushort ampId [[amplification_id]],
                               uint vertexID [[vertex_id]],
                               constant UniformsArray& uniformsArray [[buffer(BufferIndexUniforms)]],
                               constant FoveatedUpscaleParams& upscale [[buffer(BufferIndexFoveatedUpscaleParams)]]) {
    if (upscale.eyes[ampId].enabled != 0) {
        ColorInOut out;
        float2 corner = float2(vertexID == 1 ? 3.0f : -1.0f, vertexID == 2 ? 3.0f : -1.0f);
        // Any depth inside the clip volume: the fragment stage writes its own.
        out.position = float4(corner, 0.5f, 1.0f);
        out.texCoord = float2(0.0f);
        out.modelPos = float3(0.0f);
        return out;
    }
    return makeVertexOutput(in, uniformsArray.uniforms[ampId]);
}

// Screenshot vertex shader (no vertex amplification, uses view 0).
vertex ColorInOut screenshotVertexShader(Vertex in [[stage_in]],
                                         constant UniformsArray& uniformsArray [[buffer(BufferIndexUniforms)]]) {
    ColorInOut out = makeVertexOutput(in, uniformsArray.uniforms[0]);
    // The mono viewport draws the proxy from inside. At high detail scales its
    // far wall exceeds the projection's far plane, clipping away entire scenes
    // on Simulator, where setDepthClipMode(.clamp) is unsupported. Keep the
    // proxy inside the far plane without changing w or the interpolated eye ray;
    // fragmentShaderMono writes the actual raymarch hit depth.
    out.position.z = min(out.position.z, out.position.w);
    return out;
}
