// Near-range coarse raymarch (24 steps, max 12 units)
// Compiler unrolls based on FC_FRACTAL_ITERATIONS when defined.
// Type-blind: start distance and hit threshold come from the formula-declared
// march profile (PrecomputedFractalParams.deStartDistance/deHitThresholdScale).
FORCE_INLINE float SceneCoarse(float3 rO, float3 rD, FractalParams params, int iterations, int fractalType = 0, FormulaParams fp = {}, float maxRayDistance = kMaxRayDistanceDefault, float epsilonScale = 1.0f, float deHitThresholdScale = 1.0f, float deStartDistance = 0.05f)
{
    // epsilonScale (=1/effectiveScale) tightens the coarse seed on deep zoom so the
    // fine march starts near the true (sub-unit) surface rather than overshooting it.
    // A DE that reports smaller near-surface values declares a finer scale, so its
    // coarse seed is proportionally tighter (and gets a slightly larger budget).
    float t = deStartDistance;
    float hitThreshold = 0.02f * deHitThresholdScale * epsilonScale;
    int maxCoarseSteps = deHitThresholdScale < 1.0f ? 28 : 24;

    // Use MapContinuous with 0.6× iterations for smooth fractional DE.
    // This preserves thin features better than integer iterations/2 because
    // the continuous interpolation avoids the discontinuity that causes
    // the coarse pass to "jump over" fine structures.
    // The 0.6× factor balances speed (fewer iterations) vs. accuracy.
    float coarseIters = float(iterations) * 0.6f;

    for(int j = 0; j < maxCoarseSteps && t <= maxRayDistance; j++)
    {
        float3 p = fma(rD, float3(t), rO);
        float h = MapContinuousUnified(p, params, coarseIters, fractalType, fp);

        if(UNLIKELY(h < hitThreshold)) return t;

        t += h;
    }

    return kRayMissThreshold + 100.0f;
}
