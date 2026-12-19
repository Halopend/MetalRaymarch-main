// === CLASSIC LOOK: the Feb 2026 (After-Sphere era) shading and grading ===
//
// Reproduces the visionOS build of 2026-02-02 (git tag archive/After-Sphere,
// MetalRaymarch/Shaders.metal fragmentMain, ColourWithScheme and
// PostEffectsWithScheme). Selected per scene by ColorSchemeParams.classicLook;
// the flag is frame-uniform and usually baked, so the normal path pays nothing.
//
// What differs from the current look, and is restored here:
//   - colour: the 3-colour palette mix over (log|z|^2 / 3 - 1, sqrt(trap)),
//     not gradient stops. The CPU packs color1..3 into gradientStops[0..2].xyz
//     and the alt mix factors into gradientStops[3].xyz;
//   - shading: spot + a fixed sun, reflection-vector specular of power 10, no
//     ambient fill and no fresnel;
//   - fog towards a fixed blue-black, and the old cool inner-glow tint;
//   - grading: the old glow and bloom formulas, an always-on vignette and a
//     plain clip before gamma (no tonemap, no EDR).

// The era's sun vector. It was never normalized (length 0.436), which is part
// of how dim the sun term was; keep it as it was.
constant float3 kClassicSunDir = float3(0.3235f, 0.0924f, 0.2773f);
constant half3 kClassicFogColor = half3(0.02h, 0.03h, 0.04h);
constant half3 kClassicGlowColor = half3(0.02h, 0.04h, 0.1h);
constant float kClassicSpecularPower = 10.0f;
constant float kClassicSpecularIntensity = 2.0f;

// ColorSchemeParams.classicLook is a set of styles, each chosen on its own
// (ClassicStyles in ColorConfig.swift); Classic Look turns all five on.
constant int kClassicShading = 1;   // spot + fixed sun, reflection specular
constant int kClassicPalette = 2;   // the 3-colour palette mix
constant int kClassicFog = 4;       // fog towards a fixed blue-black
constant int kClassicGlow = 8;      // the old cool inner glow
constant int kClassicGrade = 16;    // old bloom, always-on vignette, plain clip

FORCE_INLINE bool classicStyleEnabled(ColorSchemeParams scheme, int style)
{
    return (scheme.classicLook & style) != 0;
}

// Era ColourWithScheme for non-neon schemes. `finalP` is the orbit's last
// point, `trap` the minimum r^2 along it (the era started the trap at 1).
FORCE_INLINE half3 ClassicColour(float3 finalP, float trap, float colorMix,
                                 constant ColorSchemeParams& liveScheme)
{
    half3 col1 = half3(liveScheme.gradientStops[0].xyz);
    half3 col2 = half3(liveScheme.gradientStops[1].xyz);
    half3 col3 = half3(liveScheme.gradientStops[2].xyz);
    half3 altFactors = half3(liveScheme.gradientStops[3].xyz);
    float r2 = max(dot(finalP, finalP), 1e-6f);
    half2 c = saturate(half2(half(0.3333f * log(r2) - 1.0f), half(sqrt(min(trap, 1.0f)))));
    half3 finalColor = mix(mix(col1, col2, c.y), col3, c.x);
    half3 altColor = half3(c.x * altFactors.x, c.y * altFactors.y, altFactors.z + 0.3h * c.y);
    return mix(finalColor, altColor, half(colorMix));
}

// Era fragmentMain lighting: spot and sun diffuse with their shadows, plus
// reflection specular. No ambient term.
FORCE_INLINE half3 ClassicShade(half3 baseColor, float3 nor, float3 marchDir,
                                float3 spot, float atten, float lightIntensity,
                                half shaSpot, half shaSun)
{
    half bri = half(max(dot(spot, nor), 0.0f) / max(atten, kPowEpsilon) * 0.25f * lightIntensity);
    half briSun = half(max(dot(kClassicSunDir, nor), 0.0f) * 0.2f);
    half3 col = (baseColor * bri * shaSpot) + (baseColor * briSun * shaSun);
    float3 ref = reflect(marchDir, nor);
    float specSpot = powr(max(dot(spot, ref), kPowEpsilon), kClassicSpecularPower) * kClassicSpecularIntensity * lightIntensity;
    float specSun = powr(max(dot(kClassicSunDir, ref), kPowEpsilon), kClassicSpecularPower) * kClassicSpecularIntensity;
    col += half3(specSpot) * shaSpot * bri;
    col += half3(specSun) * shaSun * briSun;
    return col;
}

// Era applyFog: always applied (intensity 0 still leaves exp(1.5) > 1, a no-op).
FORCE_INLINE half3 ClassicFog(half3 col, float distance, float fogIntensity)
{
    float exponent = fma(distance, -fogIntensity * 2.0f, 1.5f);
    half fogFactor = half(saturate(exp(exponent)));
    return mix(kClassicFogColor, col, fogFactor);
}

FORCE_INLINE half3 ClassicGlow(half3 col, half glow)
{
    return col + glow * glow * kClassicGlowColor;
}

// Era PostEffectsWithScheme. Hue and pulse use the CPU-integrated phases, which
// equal the era's animTime * speed * 2pi for a constant speed.
FORCE_INLINE half3 ClassicPostEffects(half3 rgb, half2 xy, ColorSchemeParams scheme,
                                      half limitFlash, half rayGlow)
{
    if (scheme.hueRotationEnabled) {
        half cosH;
        half sinH = sincos(half(fmod(scheme.hueCyclePhase, 6.28318f)), cosH);
        half3 yiq;
        yiq.x = dot(rgb, half3(0.299h, 0.587h, 0.114h));
        yiq.y = dot(rgb, half3(0.596h, -0.274h, -0.322h));
        yiq.z = dot(rgb, half3(0.211h, -0.523h, 0.312h));
        half newY = fma(yiq.y, cosH, -yiq.z * sinH);
        half newZ = fma(yiq.y, sinH, yiq.z * cosH);
        half3 rotated;
        rotated.r = fma(0.956h, newY, fma(0.621h, newZ, yiq.x));
        rotated.g = fma(-0.272h, newY, fma(-0.647h, newZ, yiq.x));
        rotated.b = fma(-1.106h, newY, fma(1.703h, newZ, yiq.x));
        rgb = mix(rgb, saturate(rotated), half(scheme.hueRotationIntensity));
    }

    half pulse = 1.0h;
    if (scheme.pulseEnabled) {
        half pulseWave = 0.5h + 0.5h * sin(half(fmod(scheme.pulseCyclePhase, 6.28318f)));
        pulse = 1.0h + half(scheme.pulseAmount) * (pulseWave - 0.5h);
    }

    half luma = dot(rgb, half3(0.2126h, 0.7152h, 0.0722h));
    rgb = mix(half3(luma), rgb, half(scheme.saturation) * pulse);
    rgb = fma(rgb - half3(0.5h), half3(scheme.contrast), half3(0.5h + scheme.brightness));

    // Era ray-step glow: brightens the pixel's own colour.
    if (scheme.glowEnabled) {
        half glowAmount = rayGlow * half(scheme.glowIntensity);
        half glowActive = step(0.01h, rayGlow) * step(0.001h, half(scheme.glowIntensity));
        half3 glowColor = rgb * fma(glowAmount, 2.0h, 1.0h);
        rgb = mix(rgb, glowColor, glowActive * glowAmount * 0.5h);
    }

    // Era bloom: a fixed cool lift above luma 0.7.
    if (scheme.bloomEnabled) {
        half brightness = dot(rgb, half3(0.299h, 0.587h, 0.114h));
        half bloomAmount = max(0.0h, brightness - 0.7h) * half(scheme.bloomStrength);
        rgb = fma(half3(0.3h, 0.3h, 0.35h), half3(bloomAmount), rgb);
    }

    rgb *= half(1.0f + scheme.highlights);

    half maxChannel = max(rgb.r, max(rgb.g, rgb.b));
    half vibranceBoost = (1.0h - maxChannel) * half(scheme.vibrance);
    half luma2 = dot(rgb, half3(0.299h, 0.587h, 0.114h));
    rgb = mix(half3(luma2), rgb, 1.0h + vibranceBoost);

    rgb = fma(half3(scheme.shadows), 1.0h - rgb, rgb);

    half curve = half(scheme.colorCurve);
    if (abs(curve) > 0.001h) {
        half exponent = 1.0h / (1.0h + curve * 0.7h);
        half3 delta = rgb - 0.5h;
        rgb = fma(sign(delta), 0.5h * powr(abs(delta) * 2.0h, half3(exponent)), half3(0.5h));
    }

    // The era vignette was always on at full strength.
    half2 q = xy * (1.0h - xy);
    half vignetteBase = max(16.0h * q.x * q.y, kPowEpsilonHalf);
    rgb *= 0.5h + 0.5h * powr(vignetteBase, 0.2h);

    if (limitFlash > 0.01h) {
        half2 edgeDist = abs(xy - 0.5h) * 2.0h;
        half edge = max(edgeDist.x, edgeDist.y);
        half edgeGlow = powr(edge, 2.0h) * limitFlash;
        rgb = mix(rgb, half3(1.0h, 0.4h, 0.1h), edgeGlow * 0.8h);
    }

    rgb = saturate(rgb);
    return powr(max(rgb, half3(kPowEpsilonHalf)), half3(scheme.gamma));
}
