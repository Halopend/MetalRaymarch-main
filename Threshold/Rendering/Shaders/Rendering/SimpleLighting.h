#ifndef THRESHOLD_SIMPLE_LIGHTING_H
#define THRESHOLD_SIMPLE_LIGHTING_H

// Matches ThresholdWeb's default surface lighting. All inputs are model-space,
// as in its WGSL shader. No shadow rays, AO samples, specular or orbit coloring.
// The normal is supplied by the renderer's existing detail-aware normal path.
FORCE_INLINE half3 ShadeSimpleSurface(float3 position, float3 normal, float ambient)
{
    const float3 light = normalize(float3(-0.5f, 0.8f, 0.7f));
    float diffuse = max(0.0f, dot(normal, light));
    float3 palette = 0.53f + 0.38f * cos(6.2831853f *
        (0.57f + 0.22f * position.y + float3(0.0f, 0.33f, 0.67f)));
    float3 linear = palette * (ambient + diffuse * (1.0f - ambient));
    // The browser resolves linear accumulation with sqrt for display. Native
    // grading/atmosphere remain downstream and can still be authored separately.
    return half3(sqrt(max(linear, float3(0.0f))));
}

#endif
