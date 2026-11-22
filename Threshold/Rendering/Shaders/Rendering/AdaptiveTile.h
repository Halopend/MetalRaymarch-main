FORCE_INLINE bool adaptiveTileMissesBounds(
    uint2 tileId, float3 marchOrigin, constant TileUniforms& uniforms,
    constant rasterization_rate_map_data& rateMapData) {
    // === BOUNDING SPHERE / BOUND TO SPACE TILE EARLY-EXIT ===
    // Before coarse raymarching, test rays at the tile center + 4 corners
    // against the bounding volumes. Only declare empty if ALL 5 rays miss.
    // Single-center probing dropped 8x8 tiles whenever a thin off-axis
    // feature crossed only the corner of the tile. A probe ray is dead when
    // it misses ANY enabled volume — visible fractal must sit inside both
    // the bounding shape and the Bound to Space room.
    if (uniforms.boundingSphereRadius > 0.0 || uniforms.boundToSpaceMode != 0) {
        // Probe geometric tile boundaries (0...8), not last-pixel centers.
            // Keep the full tile footprint for the existing bounding-volume policy.
            const float2 bsOffsets[5] = {
            float2(ADAPTIVE_TILE_SIZE * 0.5f, ADAPTIVE_TILE_SIZE * 0.5f),
            float2(0.0f, 0.0f),
            float2(float(ADAPTIVE_TILE_SIZE), 0.0f),
            float2(0.0f, float(ADAPTIVE_TILE_SIZE)),
            float2(float(ADAPTIVE_TILE_SIZE), float(ADAPTIVE_TILE_SIZE))
        };
        int bsMissCount = 0;
        for (int i = 0; i < 5; ++i) {
            float2 px = float2(tileId * ADAPTIVE_TILE_SIZE) + bsOffsets[i];
            float3 bsModelPoint = reconstructModelPoint(px, uniforms, rateMapData);
            float3 bsRd = normalize(bsModelPoint - marchOrigin);
            bool rayDead = false;
            if (uniforms.boundingSphereRadius > 0.0) {
                float cullR = boundingCullSphereRadius(uniforms.boundingSphereRadius, uniforms.boundingShapeType);
                float bsT = rayIntersectBoundingSphere(marchOrigin, bsRd, uniforms.boundingShapeCenter, cullR);
                rayDead = (bsT < 0.0);
            }
            if (!rayDead && uniforms.boundToSpaceMode != 0) {
                float probeStartT = 0.0f, probeEndT = uniforms.maxViewDistance;
                rayDead = !clampMarchToSpaceBounds(marchOrigin, bsRd, uniforms.modelToBoundSpaceMatrix,
                                                   uniforms.boundSpaceSize, uniforms.boundToSpaceMode,
                                                   probeStartT, probeEndT);
            }
            if (rayDead) bsMissCount++;
        }
        return bsMissCount == 5;
    }
    return false;
}
