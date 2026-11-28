typedef struct
{
    float4 color [[color(0)]];
    float depth [[depth(any)]]; // Output clip-space depth for async timewarp
} FragmentOutput;

typedef struct
{
    float4 position [[position]];
    // Model-space direction of this fragment's eye ray, not normalized. Linear
    // in screen position (see makeVertexOutput), so linear interpolation is
    // exact; every raymarch entry point normalizes it.
    float3 rayDir [[center_no_perspective]];
} ColorInOut;
