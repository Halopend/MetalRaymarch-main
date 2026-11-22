constant uint ADAPTIVE_TILE_SIZE = 8;

struct AdaptiveRayContext {
    float2 pixelCenter;
    float3 cameraPos;
    float3 direction;
    float3 origin;
    float3 marchDirection;
    int iterations;
    int maxSteps;
};
