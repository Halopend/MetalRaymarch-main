# Shader modules

`Threshold/Rendering/Shaders.metal` assembles the headers under
`Threshold/Rendering/Shaders/` in dependency order into one Metal
translation unit. Header fragments avoid duplicate entry points and keep the
static library and runtime custom-formula library on the same implementation.

- `Common`: shared IO, math, DE parameters/transform machinery, color, and ray setup types.
- `Rendering`: proxy vertices, scene marching, and lighting.
- `Temporal`: the frame-to-frame march guide (`MarchGuide.h`: per pixel cell for the viewport, per eye and per ray direction for the visionOS compositor) and MetalFX motion vectors for viewport upscaling.
- `Post`: edge detection, post effects, output encoding, RCAS, and MetalFX resolve.
- `Overlays`: spatial radial menu shaders.

`Scripts/expand_metal_source.py` expands the assembly for custom formulas. It
retains the formula include marker so `CustomShaderCompiler` can insert built-in
and user-defined formulas after the shared ABI and function constants. Any new
module must also appear in `Scripts/metal_embed_inputs.xcfilelist`.

Map iteration macros and the edge radius loop retain their existing arithmetic.
Changing them to typed functions or specialized radius paths requires GPU
profiling and numerical/image comparisons on the target devices.
