// Evaluate a reference grid in isolation. Use the same packed operands,
// group boundaries and input feedback as the raymarcher's domain transform.
kernel void transformGroupPreview(constant SpaceWarpStack& stack [[buffer(0)]],
                                  device float3* points [[buffer(1)]],
                                  constant float3& space [[buffer(2)]],
                                  uint index [[thread_position_in_grid]]) {
    // Global systems do not use stack operators. Show where the ray origins
    // move under inversion, or one post-fold projection onto the shell.
    // space = (inversion radius, projection radius, projection blend).
    if (space.x > 0.0f) {
        points[index] = sphericalInvertPoint(points[index], max(space.x, 0.2f));
        return;
    }
    if (space.y > 0.0f) {
        float3 p = points[index];
        points[index] = mix(p, mapProjectToSphere(p, space.y), space.z);
        return;
    }
    FractalParams params = {};
    params.spaceWarpOps = stack.ops;
    params.spaceWarpCount = stack.count;
    points[index] = spaceWarpStackTransform(points[index], params).point;
}

// One scalar per lattice vertex, in x-major order. Sampling the full volume
// retains separate layers of a shell and surfaces hidden behind other folds.
kernel void spatialSceneSamples(constant SpaceWarpStack& stack [[buffer(0)]],
                                device float* field [[buffer(1)]],
                                constant FormulaParams& formula [[buffer(2)]],
                                constant int4& info [[buffer(3)]],
                                constant PrecomputedFractalParams& precomputed [[buffer(4)]],
                                constant SceneFieldParams& objects [[buffer(5)]],
                                constant float3& domain [[buffer(6)]],
                                constant float3x3& toModel [[buffer(7)]],
                                uint index [[thread_position_in_grid]]) {
    uint n = uint(info.z);
    if (index >= n * n * n) return;
    uint3 ijk = uint3(index % n, (index / n) % n, index / (n*n));
    float3 pos = toModel * ((float3(ijk) * (2.0f / float(n-1)) - 1.0f) * domain.x);
    // Match the renderer's precomputed Mandelbox path, sphere projection,
    // and scene primitives. Head and hand interactions are camera-dependent.
    FractalParams params = makeFractalParamsFromPrecomputed(precomputed, 0.0f,
        float3(0), 0.0f, 0, 0.0f, 0, 0.0f, 0.0f, domain.y, domain.z);
    params.spaceWarpOps = stack.ops;
    params.spaceWarpCount = stack.count;
    params.sceneFields = &objects;
    field[index] = MapUnified(pos, params, info.y, info.x, formula);
}
