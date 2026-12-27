import Foundation

// The built-in filters as data only, apart from the pipelines that draw them,
// so every target that resolves a scene's references (the app, the Quick Look
// extensions, the render check) knows the same built-ins.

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
        // @group "Centre" pad x=3 y=4 flip-y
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
        // @section "Rays"
        // @param 0 "Intensity" default=1.2 min=0 max=3 step=0.01
        // @param 2 "Length" default=0.85 min=0.1 max=15 step=0.01
        // @param 1 "Decay" default=0.95 min=0.85 max=1 step=0.001
        // @param 7 "Spread" default=1 min=0.1 max=2 step=0.01
        // @param 3 "Taps" default=32 min=8 max=64 step=1
        // @section "Look"
        // @group "Tint" color r=4 g=5 b=6
        // @param 4 "Tint Red" default=1 min=0 max=1 step=0.01
        // @param 5 "Tint Green" default=0.85 min=0 max=1 step=0.01
        // @param 6 "Tint Blue" default=0.6 min=0 max=1 step=0.01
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
            float reach = max(fp.params[2], 0.0f);
            float2 stepOffset = toLight * (min(reach, 1.0f) / float(taps));
            // At 1 the march ends on the light. Past 1 there is nowhere further
            // to march, so the extra length carries the shafts further instead:
            // the fade along the march and the falloff from the light both
            // stretch by it.
            float stretch = max(reach, 1.0f);
            float3 tint = float3(fp.params[4], fp.params[5], fp.params[6]);
            float decay = pow(clamp(fp.params[1], 0.0f, 1.0f), 1.0f / stretch);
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
            float apart = length(toLight) / (input.resolution.y * max(fp.params[7], 0.01f) * stretch);
            float radial = 1.0f / (1.0f + apart * apart * 4.0f);
            return input.color + sum * (fp.params[0] * visibility * radial / float(taps));
        }
        """,
        params: [
            FormulaParamDescriptor(index: 0, name: "Intensity", default: 1.2, min: 0, max: 3, step: 0.01),
            FormulaParamDescriptor(index: 1, name: "Decay", default: 0.95, min: 0.85, max: 1, step: 0.001),
            FormulaParamDescriptor(index: 2, name: "Length", default: 0.85, min: 0.1, max: 15, step: 0.01),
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
