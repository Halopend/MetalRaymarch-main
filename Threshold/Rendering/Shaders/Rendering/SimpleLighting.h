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

// SurfaceInput carries `level`, `levelCount` and the copy-frame `orbitPoint`.
// An effect that also has to compile in an older build tests this.
#define THRESHOLD_SURFACE_LEVELS 1

struct SurfaceInput {
    float3 position;
    float3 normal;
    float3 viewDirection;
    float3 baseColor;
    PrecomputedLighting lighting;
    float time;
    bool useSceneColors;
    // The spotlight: unit direction to it and its distance attenuation.
    float3 spotDirection;
    float spotAttenuation;
    // 1 = lit. Marched only for an effect that declares `// @shadows`,
    // towards `sunDirection` (`// @sun x y z`, else the scene's sun).
    float spotShadow;
    float sunShadow;
    float3 sunDirection;
    // The orbit at the hit: its trap (minimum r^2), final point, and the
    // scene's Color Mix, for effects that colour from the fractal itself.
    // On a repeated primitive `orbitPoint` is the hit in its own copy's frame:
    // the copy's centre is the origin and its axes are the copy's own, so
    // -orbitPoint points at that centre and each component runs along one of
    // the copy's centre lines.
    float trap;
    float3 orbitPoint;
    float colorMix;
    // The camera's axes in model space: right, up, and back (towards the
    // viewer). For an effect that keeps something fixed to the view.
    float3 cameraRight;
    float3 cameraUp;
    float3 cameraBack;
    // Primitive repeat: the level that owns the hit (0 = parent, counting
    // up to levelCount - 1 for the deepest) and how many levels were walked.
    // levelCount is 0 off a repeated primitive; level is -1 on the outline.
    float level;
    float levelCount;
};

// @param 0 "Ambient Fill" default=0.16 min=0 max=1 step=0.01
FORCE_INLINE float3 BundledSurface_Simple(SurfaceInput input, FormulaParams fp) {
    float ambient = saturate(fp.params[0]);
    float3 light = normalize(float3(-0.5f, 0.8f, 0.7f));
    float diffuse = max(0.0f, dot(input.normal, light));
    float3 palette = 0.53f + 0.38f * cos(6.2831853f *
        (0.57f + 0.22f * input.position.y + float3(0.0f, 0.33f, 0.67f)));
    float3 color = input.useSceneColors ? input.baseColor : palette;
    return sqrt(max(color * (ambient + diffuse * (1.0f - ambient)), float3(0.0f)));
}

// __CUSTOM_SURFACE_EFFECT__
#ifndef THRESHOLD_CUSTOM_SURFACE_EFFECT
FORCE_INLINE float3 customSurfaceEffect(SurfaceInput input, FormulaParams fp) {
    return input.baseColor;
}
#endif

// What a custom atmosphere (`Atmosphere_<stem>`) sees, once per pixel after
// fog and glow. `distance` is the hit distance, or the miss distance when
// `hit` is false. Positions and directions are in model space.
struct AtmosphereInput {
    float3 color;
    float3 rayOrigin;
    float3 rayDirection;
    float distance;
    bool hit;
    float glow;
    float time;
    float3 fogColor;
    float fogIntensity;
    /// The march's distance evaluations over its step budget, 0...1: high
    /// where a ray crept along a surface or grazed one and went on.
    float steps;
};

// The bundled Iteration Glow atmosphere, compiled into every scene shader so
// choosing it needs no shader compile (Uniforms.atmosphereEffect.mode 1).
// Keep in step with BundledAtmosphereEffects.iterationGlow's source.
FORCE_INLINE float3 BundledAtmosphere_IterationGlow(AtmosphereInput input, FormulaParams fp) {
    float s = saturate(input.steps);
    float halo = pow(s, fp.params[1]);
    float warm = s * s;
    float3 haloColor = float3(fp.params[2], fp.params[3], fp.params[4]);
    float3 warmColor = float3(fp.params[5], fp.params[6], fp.params[7]);
    return input.color + fp.params[0] * (haloColor * halo + warmColor * warm * 0.6f);
}

// __CUSTOM_ATMOSPHERE_EFFECT__
#ifndef THRESHOLD_CUSTOM_ATMOSPHERE_EFFECT
FORCE_INLINE float3 customAtmosphereEffect(AtmosphereInput input, FormulaParams fp) {
    return input.color;
}
#endif

FORCE_INLINE half3 ShadeSurfaceEffect(float3 p, float3 normal, float3 viewDirection,
    half3 baseColor, PrecomputedLighting lighting, float time, SurfaceEffectUniforms effect,
    float4 spotData = float4(0.0f, 0.0f, 1.0f, 1.0f), half spotShadow = 1.0h, half sunShadow = 1.0h,
    float3 sunDirection = float3(0.0f, 1.0f, 0.0f), float trap = 0.0f, float3 orbitPoint = float3(0.0f),
    float colorMix = 0.0f, float3 cameraRight = float3(1.0f, 0.0f, 0.0f),
    float3 cameraUp = float3(0.0f, 1.0f, 0.0f), float3 cameraBack = float3(0.0f, 0.0f, 1.0f),
    float level = 0.0f, float levelCount = 0.0f) {
    SurfaceInput input = {p, normal, viewDirection, float3(baseColor), lighting, time, effect.useSceneColors != 0,
                          spotData.xyz, spotData.w, float(spotShadow), float(sunShadow), sunDirection,
                          trap, orbitPoint, colorMix, cameraRight, cameraUp, cameraBack,
                          level, levelCount};
    return half3(effect.mode == 1 ? BundledSurface_Simple(input, effect.parameters)
                                 : customSurfaceEffect(input, effect.parameters));
}
#endif
