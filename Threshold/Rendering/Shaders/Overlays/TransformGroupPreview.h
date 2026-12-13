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
