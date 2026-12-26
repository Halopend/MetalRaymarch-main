//
//  ShaderTypes.h
//

//
//  Header containing types and enum constants shared between Metal shaders and Swift/ObjC source
//
#ifndef ShaderTypes_h
#define ShaderTypes_h

#ifdef __METAL_VERSION__
#define NS_ENUM(_type, _name) enum _name : _type _name; enum _name : _type
typedef metal::int32_t EnumBackingType;
#elif defined(__OBJC__)
#include <Foundation/Foundation.h>
typedef NSInteger EnumBackingType;
#else
#include <stdint.h>
#ifndef NS_ENUM
    #define NS_ENUM(_type, _name) enum _name
#endif
typedef int32_t EnumBackingType;
#endif

#include <simd/simd.h>

#ifndef __METAL_VERSION__
#ifdef __cplusplus
extern "C" {
#endif
int ThresholdLLVMProfileIsInstrumented(void);
int ThresholdLLVMProfileWriteFile(void);
#ifdef __cplusplus
}
#endif
#endif

typedef NS_ENUM(EnumBackingType, BufferIndex)
{
    BufferIndexMeshPositions = 0,
    BufferIndexMeshGenerics  = 1,
    BufferIndexUniforms      = 2,
    BufferIndexBenchCounters = 3,  // device atomic_uint[2] = {stepSum, hitCount} for the benchmark iteration counter; [6] with {allRayStepSum, rayCount, missStepSum, marchedMissCount} when benchCollectSteps == 2
    // March guide (the arguments exist when FCIndexMarchGuide is baked true).
    BufferIndexMarchGuideParams = 4, // constant MarchGuideParams (viewport) / MarchGuideStereoParams (compositor)
    BufferIndexMarchGuideRead   = 5, // previous frame's pyramid (uint bit patterns of float distances)
    BufferIndexMarchGuideWrite  = 6, // this frame's level 0, filled with atomic min
    // Foveated upscale (compositor entry points only; always bound, see FoveatedUpscaleParams).
    BufferIndexFoveatedUpscaleParams = 7, // constant FoveatedUpscaleParams, vertex and fragment
    BufferIndexFoveatedUpscaleLUT    = 8  // const device float[]: per-eye physical → screen tables
};

typedef NS_ENUM(EnumBackingType, VertexAttribute)
{
    VertexAttributePosition  = 0,
    VertexAttributeTexcoord  = 1,
};

// Function constant indices for shader specialization
// When defined, these become compile-time constants enabling automatic loop unrolling
// and dead code elimination by the Metal compiler.
typedef NS_ENUM(EnumBackingType, FunctionConstantIndex)
{
    FCIndexFractalIterations   = 0,  // int: Fractal iteration count (enables Map() loop auto-unrolling)
    FCIndexShadowIterations    = 1,  // int: Shadow iteration count
    FCIndexSafetyBubbleEnabled = 2,  // bool: Safety bubble feature toggle
    FCIndexHasSpaceWarp        = 3,  // bool: Compile out the space-warp seam when unused
    FCIndexQualityMode         = 4,  // int: 0=high, 1=medium, 2=low - controls feature degradation
    // 5 was FCIndexDebugHierarchical (removed); the slot stays unused.
    // 6 was FCIndexMaxRaySteps (removed: the step budget is a uniform); the slot stays unused.
    FCIndexFractalType         = 7,  // int: Devirtualize FractalDE_Dispatch
    FCIndexNeonModeEnabled     = 8,  // bool: Toggle neon orbit traps
    // 9 was FCIndexColorIterations (removed: no shader read it; colour iterations are a uniform); the slot stays unused.
    // 10 was FCIndexShareShadows (removed); the slot stays unused.
    FCIndexShadowsEnabled      = 11, // bool: Toggle shadow computation
    FCIndexMandelbulbPower     = 12, // int: Bake Mandelbulb power for fastPowR optimization
    // 16 was FCIndexHasEnvScrunch (removed); the slot stays unused.
    FCIndexSphereProjection    = 17, // bool: Compile out per-fold sphere projection when unused
    FCIndexHasHandField        = 18, // bool: Compile out the tracked-hand DE tail when unused
    FCIndexWarpTypeMask        = 19, // int: bitmask of space-warp op types in the authored stack (bit 31 = repeat groups, kWarpTypeMaskGroupBit)
    FCIndexHasScenePrimitives  = 20, // bool: Compile out the scene-primitive union tail when the scene has none
    FCIndexBubbleSphere        = 21, // bool: Safety bubble is the pure sphere (shape 0); only ever baked true
    FCIndexSmartAdvance        = 22, // bool: Bake the smart-advance march toggle
    FCIndexConeCoverageAA      = 23, // bool: Bake the cone-coverage silhouette AA toggle
    FCIndexMarchGuide          = 24, // bool: Entry point takes the frame-to-frame march guide buffers
    FCIndexFoldSeams           = 25, // bool: Compile in the glowing fold seams (Coloring > Mapping toggle)
    FCIndexLiveIterations      = 26, // bool: The iteration count is read per frame (music drives it); set instead of index 0
};

// Fractal type selection
typedef NS_ENUM(EnumBackingType, FractalType)
{
    FractalTypeMandelbox         = 0,
    FractalTypeMandelbulb        = 1,
    FractalTypeMenger            = 2,
    // NOTE: 5 was `mandelbulbJulia`, now the Julia toggle on Mandelbulb
    // (params[8]); old scenes decode to Mandelbulb. Do not reuse it.
    FractalTypeQuaternionJulia   = 6,
    FractalTypeOctahedron        = 11,
    FractalTypeMengerSphere        = 14,
    FractalTypeTheliPseudoKleinian = 15,
    FractalTypeKleinian              = 17,
    // NOTE: 18 was `boxFoldMandelbulb`, now Mandelbulb plus a Box Fold step in
    // the Transformations stack; old scenes are migrated. Do not reuse it.
    // NOTE: 20 was the removed `boxSphereFolder` type (see FractalModelType
    // back-compat decode). Do not reuse it.
    // NOTE: 21 is reserved — the legacy `mandelboxSphereProjection` type folded
    // into base Mandelbox + the Space-tab Sphere Projection control (see
    // FractalModelType back-compat decode). Do not reuse it.
    // NOTE: 22 was the removed `bulatovLimitSet` type (see FractalModelType
    // back-compat decode). Do not reuse it.
    // Analytic seed selected by the Transformations primitive menu. This is
    // statically compiled so selecting a trusted primitive never invokes the
    // runtime Metal compiler on memory-constrained iPad hardware.
    FractalTypeConstructionPrimitive = 23,
    // Sentinel for runtime-compiled custom DE formulas (.threshfx).
    // The static dispatch in FractalFormulas.h returns far for this value;
    // custom rendering uses a separately-compiled MTLLibrary.
    FractalTypeCustom                  = 1000,
};

// === FORMULA PARAMETERS ===
// Generic parameter block for non-Mandelbox fractal formulas.
// 16 float slots + 2 rotation matrices, bridging Swift ↔ GPU.
enum {
    FormulaRotationFlagRot1NonIdentity = 1 << 0,
    FormulaRotationFlagRot2NonIdentity = 1 << 1,
};

typedef struct
{
    float params[16];                  // Up to 16 formula-specific parameters
    matrix_float3x3 rotMatrix1;        // Primary rotation matrix
    matrix_float3x3 rotMatrix2;        // Secondary rotation matrix (IFS types)
    uint32_t rotationFlags;            // Bitmask of FormulaRotationFlag* (precomputed on CPU)
    uint32_t _formulaPad[3];           // Keep 16-byte alignment for uniform packing
} FormulaParams;

// Maximum gradient stops supported (matches GradientColorSystem.swift)
#define MAX_GRADIENT_STOPS 8

// Color scheme parameters passed to shader
// Allows full customization of the fractal coloring
typedef struct
{
    // Post-processing adjustments
    float saturation;                 // Color saturation multiplier (default 1.5)
    float contrast;                   // Contrast about 0.5 (1.0 = unchanged)
    float gamma;                      // Gamma correction (default 0.5)
    float brightness;                 // Brightness offset (default 0.0)
    float vibrance;                   // Saturation that protects highlights
    float colorCurve;                 // Midtone curve adjustment
    float shadows;                    // Shadow adjustment
    float highlights;                 // Highlight adjustment
    int cellShadingEnabled;           // 0 = smooth lighting, 1 = quantized diffuse bands
    float cellShadingLevels;          // Number of lighting bands (2-8)
    float aoStrength;                 // Ambient-occlusion blend (0 = old flat hemisphere ambient, default; 1 = full SDF AO march)
    float tonemapStrength;            // Filmic (ACES) tonemap blend (0 = old plain clamp, default; 1 = full filmic curve)
    float vignetteStrength;           // Output vignette blend (0 = off; 1 = historical look)
    
    // Neon mode parameters (HSV-based orbit trap coloring)
    float neonIntensity;              // 0 = off, 1 = full neon mode
    float hueFrequency;               // Frequency of hue variation (default 3.0)
    float hueOffset;                  // Base hue offset (default 0.0)
    float bandFrequency;              // Distance band frequency for glow rings (default 8.0)
    float glowSharpness;              // How sharp the bright cores are (default 3.0)
    float saturationPower;            // Power for saturation curve, <1 flattens to 1.0 (default 0.4)
    
    // === GRADIENT COLORING SYSTEM ===
    // Replaces fixed 3-color palettes with up to 8 user-defined gradient stops.
    // Each stop packs color (xyz) + position (w) into a float4.
    vector_float4 gradientStops[MAX_GRADIENT_STOPS]; // float4(r, g, b, position)
    int gradientStopCount;            // Number of active stops (0 = fall back to white)
    int colorMappingMode;             // 0=orbitTrap, 1=iterations, 2=zDepth, 3=angle, 4=normal, 5=blended
    float gradientRepeat;             // How many times gradient repeats (default 1.0)
    float gradientOffset;             // Shifts gradient start (0-1)
    float gradientSmoothing;          // 0 = linear, 1 = smoothstep easing (default 1.0)
    int gradientLoopSmooth;           // 0 = hard cut at edges, 1 = smooth wrap (last stop blends to first)
    float _gradPad[1];                // Alignment padding for gradient section
    
    // === MODULAR LIGHTING EFFECTS ===
    // Animation time (shared by all effects)
    float animTime;                   // Current animation time (seconds)
    
    // Hue Rotation Effect - rotates colors through YIQ space
    int hueRotationEnabled;           // 0 = off, 1 = on
    float hueCyclePhase;              // Pre-integrated rotation phase in radians (∫ speed·dt on CPU, treble boost baked in) — avoids phase snaps on speed/audio changes
    float hueRotationIntensity;       // Blend intensity (0-1), prevents overpowering

    // Pulse Effect - rhythmic brightness/saturation variation
    int pulseEnabled;                 // 0 = off, 1 = on
    float pulseCyclePhase;            // Pre-integrated pulse phase in radians (∫ speed·dt on CPU) — avoids phase snaps on speed changes
    float pulseAmount;                // Pulse intensity (0-1)
    
    // Glow Effect - ray-step based inner glow
    int glowEnabled;                  // 0 = off, 1 = on
    float glowIntensity;              // Glow brightness (0-1)
    
    // Bloom Effect - bright areas bleed
    int bloomEnabled;                 // 0 = off, 1 = on
    float bloomStrength;              // Bloom intensity (0-1)

    // Screen-space edge detector (fragment path; compute path remains unchanged)
    int edgeDetectionEnabled;         // 0 = off, 1 = on
    float edgeDetectionStrength;      // Outline blend amount (0-1)
    float edgeDetectionThreshold;     // Luminance gradient threshold
    float edgeDetectionSoftness;       // Threshold transition width
    int edgeDetectionWindowRadius;     // Sliding-window radius: 1...3
    
    // Beat Flash Effect - music-driven edge glow
    int beatFlashEnabled;             // 0 = off, 1 = on
    float beatFlashIntensity;         // Flash strength (0-1), multiplied by beat level

    // Display peak this frame in SDR-white units (display state, not artistic:
    // the renderer stamps it per frame from the screen's EDR headroom). 1 = SDR
    // display or SDR-pinned target (benchmark captures); >1 = grading may send
    // highlight energy above SDR white up to this value. The shader clamps to
    // >= 1, so a zero-initialized struct behaves as SDR.
    float edrHeadroom;
    // RGB10 colors occupy ColorSchemeParams' former 8-byte trailing alignment
    // pad, keeping Uniforms within its existing 2 KB budget.
    uint32_t glowColorRGB10;
    uint32_t bloomColorRGB10;

    // Note: fog is handled entirely by PrecomputedFog — no per-pixel fog fields here.
    // fogEnabled/fogIntensity live in RenderSettings for CPU precomputation only.
} ColorSchemeParams;

// === PRECOMPUTED FRACTAL PARAMETERS ===
// These are frame-uniform values computed once on CPU and shared by all pixels.
// This eliminates redundant per-pixel calculations like expensive powr() calls.
// All formula-declared geometry data the DE needs travels here — march and DE
// signatures never carry formula-specific loose arguments.
typedef struct
{
    vector_float4 scale;              // fractalScale / minDistance (xyz), abs(w)
    float absScalem1;                 // abs(fractalScale - 1.0)
    float absScalePow;                // powr(abs(fractalScale), 1 - iterations) - EXPENSIVE, precompute!
    float invSphereRadiusSq;          // 1.0 / (sphereRadius * sphereRadius)
    float sphereRadiusSq;             // sphereRadius * sphereRadius
    float foldingLimit;               // Box-fold clamp (per-scene shape parameter, default 1.0)
    // ── DE MARCH PROFILE ─────────────────────────────────────────────────────
    // Numerical facts DECLARED by the active formula (FractalModelType.deMarchProfile;
    // user .threshfx DEs get the conservative default). The march contains NO
    // fractal-type logic — these three floats are the only per-formula march
    // tuning, exactly like the fields above are per-formula geometry data.
    float deOmegaCap;                 // Heuristic over-relaxation ceiling (1.0 = plain tracing)
    float deHitThresholdScale;        // Acceptance-floor scale; a DE reporting ~N× smaller near-surface distances declares 1/N
    float deStartDistance;            // Near-camera march start; tiny-DE formulas declare a smaller start
} PrecomputedFractalParams;

// === PRECOMPUTED LIGHTING ===
// Spotlight position/intensity depend only on time + lighting mode, and the
// vibrance/softness sun blend depends only on frame-uniform settings.
// Computing any of these per-pixel wastes GPU cycles on identical results.
typedef struct
{
    vector_float3 spotLightPosition;  // Precomputed spotlight world position
    float lightIntensity;             // BLENDED intensity (mode base × vibrance/softness scale)
    // Scene Lights (these three fill what was padding; the layout is unchanged).
    float spotSize;                   // 0…1: how large surface effects draw the spotlight's reflection
    float spotWarmth;                 // -1 cool … 1 warm; 0 = white
    float sunStrength;                // 1 = as before; already folded into sunDiffuseScale
    vector_float3 sunDir;             // Blended sun direction (soft ↔ sharp by vibrance/softness)
    float sunDiffuseScale;            // Blended sun diffuse scale
    float specPower;                  // mix(20, 110, saturate(1 - lightingSoftness))
    vector_float2 surfaceLighting;    // x: simple lighting enabled; y: ambient fill (reuses padding)
} PrecomputedLighting;

// === PRECOMPUTED AUDIO ===
// Packs per-band audio energy plus aggregate meters for reuse across shaders.
typedef struct {
    FormulaParams parameters;
    int mode; // 0: standard, 1: bundled Simple, 2: external surface shader
    int useSceneColors;
    int shadows;                      // 1: march spot and sun shadows into SurfaceInput (// @shadows)
    vector_float3 sunDirection;       // the sun those shadows face (// @sun x y z); zero = the scene's sun
} SurfaceEffectUniforms;

// A custom atmosphere (`.threshfx` kind "atmosphere"): runs once per pixel
// after fog and glow, with the ray and its hit distance (SimpleLighting.h).
typedef struct {
    FormulaParams parameters;
    int mode; // 0: none, 1: bundled Iteration Glow (static), 2: external atmosphere shader
    int fullSteps; // 1: every ray starts cold, so its step count covers the open space too (MarchGuide)
    int readsSteps; // 1: the atmosphere uses AtmosphereInput.steps, so the march must keep its count continuous
    int _atmospherePad;
} AtmosphereEffectUniforms;

// Glowing fold seams (Coloring > Mapping): emission along the creases the
// first `depth` fold iterations leave in the surface. The code is compiled in
// only when FC_SEAMS is baked true (a toggle, never a slider value).
typedef struct {
    vector_float3 color;          // linear rgb
    float intensity;              // 0 = off
    float sharpness;              // falloff: exp(-sharpness * distance / hit distance)
    int depth;                    // fold iterations measured, 1...8
    int _foldSeamPad;
} FoldSeamUniforms;

typedef struct
{
    vector_float4 bands;   // x=bass, y=mid, z=treble, w=beat intensity
    vector_float2 energy;  // x=peak of bands, y=weighted energy (bass-heavy)
    vector_float2 pad;     // Alignment padding
} PrecomputedAudio;

// === PRECOMPUTED FOG ===
// Captures fog scalars that benefit from CPU-side precomputation.
typedef struct
{
    vector_float4 fog;   // x=intensity, y=1/intensity (0 if disabled), z/w=unused
    vector_float4 color; // xyz=fog tint, w=unused
} PrecomputedFog;

// === COMPOSABLE DOMAIN-TRANSFORM STACK ===
// A user-ordered list of domain warps applied to the sample point before the
// fractal DE (Twist / Bend / folds / inversion / kaleidoscope / ripple). The
// stack is FRAME-UNIFORM, so the GPU loop + per-op switch are wavefront-coherent.
// An empty stack (count == 0) early-outs to identity. Scalars are packed (no
// vector_float3) to keep the array's Swift<->Metal layout tuple-free & 4-aligned.
#define kMaxSpaceWarpOps 8
#define kMaxSpaceWarpGroupIterations 16
#define kSpaceWarpGroupLengthMask 0xff
#define kSpaceWarpGroupIterationShift 8
#define kSpaceWarpGroupIterationMask 0xff
#define kSpaceWarpGroupMandelboxFeedback (1 << 16)
// The group header is the low 17 bits. The bits above mark a step that spans
// two slots (the general Möbius step); a group's length counts slots.
#define kSpaceWarpGroupMask 0x1ffff
#define kSpaceWarpWideHead (1 << 17)
#define kSpaceWarpWideTail (1 << 18)
#define kSpaceWarpMobiusInvert (1 << 19)
#define kSpaceWarpMobiusLimit (1 << 20)
typedef struct
{
    // p1/p2/axis are GPU-READY (precomputed when the stack or audio offsets change so the
    // per-step Metal warp fns never redo normalize / log / π÷N / squares / clamps).
    // Additional packed operands by type (strength, p1, p2, axis):
    // 22 Vortex          turn in degrees, radius, unused, unit axis
    // 23 Spiral Repeat   degrees per octave, log(scale), zoom phase, unit axis × initial radius
    // 24 Julia Step      iteration count, real offset, imaginary offset, unused
    // 25 Pinch & Bulge   signed amount, radius, unused, raw centre
    // 26 Helical Repeat  degrees per layer, rise, orbit radius, unused
    // 27 Mandelbulb Step power, bailout², Julia flag (0/1), raw Julia constant
    // 28 Ring Wrap       ring radius, cell angle 2π/N, 2/(chord ÷ arc)², unit axis
    // 29 4D Rotate       turn in degrees, radius, sin(turn/2), unit axis
    // 30 Möbius          shift k (−0.95…0.95), radius, sin(twist/2), unit axis × (1 + step safety)
    //    General Möbius  two slots, p ↦ t + g·(Q x Q*) with x = p − c. Slot A: ±R² when inverting
    //                    (else ±1, the sign of the scale), step safety, Q.w, centre c, groupControl
    //                    has kSpaceWarpWideHead. Slot B: type 30, Q.x, Q.y, Q.z, translation t,
    //                    groupControl == kSpaceWarpWideTail. Q = √|scale| · unit quaternion, w ≥ 0.
    int   type;       // SpaceWarpKind raw; 0...30
    float strength;   // Fold blend or warp magnitude; signed factor for Scale/Mandelbox Step; Rotate's angle in degrees (the shader reads p1/p2).
    float p1;         // PRECOMPUTED: boxFold L · sphere/circle minR² · inversion R² · kaleido seg(π/N) · ripple freq · shell/base spacing · scaleRepeat log(scale) · Rotate cos θ
    float p2;         // Sphere/circle maxR², Twist handedness (+1 or -1), Ripple phase (radians), Kaleidoscope rotation (radians), Shells offset (distance), Scale Repeat zoom phase (fraction), Tiling mirror-cells flag, Rotate sin θ
    float axisX;      // PRE-NORMALIZED axis (Twist/Bend/Ripple/Kaleidoscope/Tube Fold/Rotate) · RAW vector (Offset Fold and Move offset, Sphere Inversion centre) · per-axis Tiling cell edge, Box Fold limit, Mirror Fold share · Mandelbox Step fixed radius² · Compression Shells flat core · Scale Repeat log(initial radius)
    float axisY;      // Compression Shells: displacement divisor (1.5 / shoulder width)
    float axisZ;      // Coxeter / Icosahedral Space Cut: user-authored vertical source angle (radians)
    // First op in a repeat group: low 8 bits = contiguous group length, next
    // 8 bits = pass count, and bit 16 enables Mandelbox `+ original point`
    // feedback after each complete pass. Zero means an ordinary one-pass op.
    // This occupies the former padding slot, preserving the 32-byte ABI stride.
    int   groupControl;
} SpaceWarpOp;
typedef struct
{
    SpaceWarpOp ops[kMaxSpaceWarpOps];
    int count;        // number of active ops (0 = stack off → identity)
    int _pad0; int _pad1; int _pad2;  // 16-byte tail alignment
} SpaceWarpStack;

// === SCENE-LEVEL SDF OBJECTS ===
// Independently placed primitives unioned with the active fractal. Records live
// directly in the frame-uniform block: eight objects cost 256 bytes but avoid a
// second mutable bindless allocation and keep all render paths in lockstep.
#define kMaxScenePrimitives 8
typedef struct
{
    vector_float4 positionScale;  // xyz = model-space position, w = uniform scale
    vector_float4 dimensionsKind; // xyz = kind-specific dimensions, w = stable selector
} ScenePrimitiveGPU;

// === PRIMITIVE REPEATS ===
// Self-similar copies of the base construction primitive on a polytope's
// corners, edges or faces, one record per level. PrimitiveRepeat.gpuRecord
// works the recipe out on the CPU; primitiveRepeatDistance in FractalCommon.h
// walks the levels of the first record. The math is derived in
// Context/GENERATION_CORE_DERIVATIONS.md.
#define kMaxPrimitiveRepeats 1
#define kMaxRepeatLevels 8
// PrimitiveRepeatLevelGPU.mirror2.w, as a whole number.
#define kRepeatLevelDrawn 1
#define kRepeatLevelSubtract 2
#define kRepeatLevelIntersect 4
// The level's copies sit on a solid around the same centre as the level before
// it, and the solid's edges are drawn: Kepler's nested solids.
#define kRepeatLevelNested 8
// PrimitiveRepeatLevelGPU.mirror1.w, as a whole number: how a point is brought
// into the first chamber (derivations, section 2.1). Sorting the coordinates'
// sizes does it for the cube, octahedron and tetrahedron. The others drop signs
// and reflect in the one slanted mirror, as many rounds as the code holds.
#define kRepeatFoldSort 1
// Tetrahedron: the last coordinate takes the sign of the three multiplied.
#define kRepeatFoldSortSigned 2
// The sign of x is dropped too, not only those of y and z.
#define kRepeatFoldDropsX 4
// The slanted mirror is mirror0, as for a polygon, and not mirror1.
#define kRepeatFoldByFirst 8
#define kRepeatFoldRound 16
// SceneFieldParams.primitiveRepeatTraits: what holds for every walked level.
#define kRepeatNoNested 1
#define kRepeatOnlyAdds 2
#define kRepeatNoBlend 4
// Times the fold code that all levels share; 0 when they differ.
#define kRepeatSharedFold 256
// Radius of a nested solid's edges, as a share of its corner radius.
#define kRepeatEdgeThickness 0.006f
// Levels 1 to 8 in the order they are walked; a skipped level has no record.
typedef struct
{
    vector_float4 mirror0;  // xyz = mirror normal, w = copy size / size of the level it grows on
    vector_float4 mirror1;  // xyz = mirror normal, w = kRepeatFold* code
    vector_float4 mirror2;  // xyz = mirror normal, w = kRepeatLevel* flags
    vector_float4 centre;   // xyz = copy centre, w = blend width per unit of this level's scale
    vector_float4 step0;    // xyz = column 0 of turn / size, w = reach of this level and all after it
    vector_float4 step1;    // xyz = column 1, w = shape selector (negative = the scene's primitive, as -1 - its selector)
    vector_float4 step2;    // xyz = column 2, w = place on the gradient (negative = by level)
    // x, y = the shape's params[1], params[2]; z = widest blend still to come,
    // per unit of the scale before this level; w = 0 when the walk goes on
    // from any distance, else the least share of the way to
    // the reach ball that a shape still to come measures.
    vector_float4 extra;
} PrimitiveRepeatLevelGPU;

typedef struct
{
    // x = walked levels (may be fractional: the last one is part grown),
    // y = size the parent is drawn at (0 = not drawn), z = polytope outline radius (0 = hidden),
    // w = the parent's place on the gradient (negative = by level)
    vector_float4 header;
    PrimitiveRepeatLevelGPU levels[kMaxRepeatLevels];
} PrimitiveRepeatGPU;

// The scene-object block: analytic objects use dimensionsKind directly.
typedef struct
{
    ScenePrimitiveGPU scenePrimitives[kMaxScenePrimitives];
    int scenePrimitiveCount;
    int primitiveRepeatCount;
    // Whole numbers worked out from the recipe (packedSceneFields), so that a
    // scene's first compile bakes them and leaves out what the recipe does not
    // use, before the recipe itself has settled. 0 promises nothing.
    int primitiveRepeatShape;   // 1 + the selector every shape is drawn with
    int primitiveRepeatTraits;  // kRepeatNoNested..., and the shared fold
    PrimitiveRepeatGPU primitiveRepeats[kMaxPrimitiveRepeats];
} SceneFieldParams;

// Hand Attraction + forearm capsules, grouped so the block lives ONCE in the
// constant Uniforms buffer and FractalParams (by-value through
// the DE hot path) carries only a `constant HandFieldParams*` — the same
// pointer indirection as SpaceWarpOp/SceneFieldParams (TECH_DEBT.md #8d: the
// flat copy of these fields was 168 B of the 320 B FractalParams).
// Hand active flags ride in the position .w lanes (1 = tracked / 0) to avoid
// float3+int padding waste.
typedef struct
{
    int enabled;              // master on/off (0/1)
    float radius;             // per-hand influence radius, model units
    float strength;           // signed: >0 = Attract (pull toward), <0 = Repel
    int pocketEnabled;        // Attract-only: carve a small pocket at the hand
    vector_float4 shape;      // x = ball size (×radius), y = blend softness (×ball), z = pocket size (×ball), w = pocket softness (×pocket)
    vector_float4 leftHand;   // xyz = palm (model space), w = 1 tracked / 0
    vector_float4 rightHand;  // xyz = palm (model space), w = 1 tracked / 0
    vector_float4 leftForearmA;  // xyz = wrist (model space), w = 1 tracked / 0
    vector_float4 leftForearmB;  // xyz = elbow (model space), w = capsule radius (model units; 0 = forearms off)
    vector_float4 rightForearmA;
    vector_float4 rightForearmB;
} HandFieldParams;

typedef struct
{
    matrix_float4x4 projectionMatrix;
    matrix_float4x4 modelViewMatrix;
    matrix_float4x4 inverseModelViewMatrix;
    float time;
    float minDistance;
    float fractalScale;
    int fractalIterations;
    int maxRaySteps;
    float maxViewDistance;
    // Infinite zoom: 1/max(effectiveScale,1). Scales the raymarch hit-threshold
    // floor down as you zoom in so fine detail keeps resolving (1.0 at base zoom
    // → byte-identical). See the RenderSettings infinite-zoom driver.
    float marchEpsilonScale;
    float colorMix;
    float glowIntensity;
    float foldingLimit;      // Box folding limit (default 1.0)
    float sphereRadius;      // Sphere folding radius (default 0.5)
    float safetyBubbleRadius; // Safety bubble radius (meters)
    int safetyBubbleEnabled;  // Enable safety bubble (0/1)
    float safetyBubbleShape;  // 0 = sphere, 1 = cube, intermediate = morph (no rotation)
    int safetyBubbleFadeEnabled;  // Enable smooth fade transition (0/1)
    float safetyBubbleFadeWidth;  // Width of fade region beyond inner radius
    float safetyBubbleStrength;   // Temporal fade strength (0=off, 1=fully active)

    // Hand Attraction (visionOS only): a per-hand interaction sphere that pulls
    // the fractal surface toward each tracked palm — inverse of the safety
    // bubble's push-away carve. Positions are MODEL-space (same transform the
    // march runs in), computed on CPU each frame from the ARKit hand anchors.
    // Hand Attraction + forearms, nested so FractalParams can point at the
    // block instead of copying it (TECH_DEBT.md #8d).
    HandFieldParams handField;

    float colorIterations;   // How many iterations contribute to color
    float limitFlash;        // Edge flash when gesture hits limit (0-1)
    int fractalType;         // 0=Mandelbox, 1-14=formula types (see FractalType enum)
    float lightingSoftness;  // 0 = current vibrance-driven sharp lighting, 1 = classic soft lighting
    int sphericalInversionMode; // 0=off, 1=outward-in ray inversion
    float sphericalInversionRadius; // Radius for spherical inversion mode
    float sphereProjectionBlend;    // 0 = off; >0 blends a post-fold radial sphere projection (Mandelbox fast path)
    float sphereProjectionRadius;   // Target radius for the post-fold sphere projection
    float spaceWarpStrength;        // 0 = off; drives the custom space warp (built-in Twist or a loaded .threshfx warp)
    float spaceWarpParam1;          // generic warp params (meaning defined by the active warp)
    float spaceWarpParam2;
    float spaceWarpParam3;
    vector_float3 spaceWarpAxis;    // Built-in Twist rotation axis (orientation); normalized on GPU. Origin = spaceWarpParam1/2/3
    SpaceWarpStack spaceWarpStack;  // Composable domain-transform stack (Transformations UI). count==0 = off.
    // === GMT-FRACTALS INSPIRED OPTIMIZATIONS ===
    float stepMultiplier;    // Ray step over-relaxation factor (0.5-1.5, default 1.0)
    float boundingSphereRadius; // Bounding sphere for early ray rejection (0 = disabled)
    int smartAdvanceEnabled; // 1 = grazing-aware lead-ahead sphere tracing (reads the along-ray DE gradient to step further through grazing/receding regions)
    float coneMarchScale;    // Cone marching: per-distance growth of the march hit threshold (= projected pixel footprint × stop margin). 0 = off
    int coneCoverageAAEnabled; // 1 = CTSS-lite silhouette AA: composite near-miss edges over background by cone-footprint coverage (fragment path). 0 = off
    int shadowsEnabled;      // 0 = skip the per-pixel shadow marches (flat, cheaper lighting); 1 = full soft shadows
    int benchCollectSteps;   // 1 = accumulate per-ray march step counts into BufferIndexBenchCounters (benchmark only); 2 = also over rays that miss (Mac harness)

    // Lateral pixel footprint for cone silhouette anti-aliasing.
    float pixelFootprintPerDist;

    vector_float4 floorPlane; // xyz = model-space normal, w = plane constant
    vector_float4 floorCenterRadius; // xyz = model-space center, w = radius in model units
    
    FormulaParams formulaParams;  // Generic formula parameters (non-Mandelbox)
    
    // === PRECOMPUTED VALUES (frame-uniform, computed on CPU) ===
    PrecomputedFractalParams precomputedFractal;  // Eliminates per-pixel powr() and division
    SurfaceEffectUniforms surfaceEffect;
    PrecomputedLighting precomputedLighting;      // Eliminates per-pixel CameraPath() and trig
    PrecomputedAudio precomputedAudio;            // Aggregated audio energy
    PrecomputedFog precomputedFog;                // Fog helpers
    ColorSchemeParams colorScheme;  // Color scheme parameters for palette control

    // Benchmark-only shading-ablation selector (0 in normal use; >=10 activates
    // fragmentMain's benchAblate dissection branches — set by the Mac headless
    // benchmark harness via THRESHOLD_BENCHMARK_ABLATE).
    uint32_t benchAblate;

    // 1 = miss rays write alpha 0 (premultiplied) so the compositor shows
    // passthrough instead of the black background — Partial immersion on
    // visionOS. Glow/fog on miss pixels stays in RGB, which composites
    // additively over passthrough under premultiplied alpha. 0 everywhere else.
    int passthroughBackground;

    // Bounding-edge treatment; only meaningful while boundingSphereRadius > 0.
    // 0 = off (hard clip). 1 = Ghost Fade: fades RGB (and alpha, when
    // passthroughBackground is set) over the outer ~third of the sphere —
    // translucent near the boundary. 2 = Inner Shadow: fades RGB only over a
    // band whose width is boundingShadowDepth, staying fully opaque.
    int boundingFogEnabled;
    // Inner Shadow band width, as a fraction of boundingSphereRadius (0-1).
    // Only used while boundingFogEnabled == 2.
    float boundingShadowDepth;
    // Bounding Shape family/preset — same encoding as safetyBubbleShape:
    // 0...1 = sphere/cube morph, 2...6 = discrete platonic solids (see
    // SafetyBubbleShapePreset). Feeds safetyBubbleDistance() directly.
    float boundingShapeType;

    // === BOUND TO SPACE (sensed/manual rectangular-room clip) ===
    // `modelToBoundSpaceMatrix` maps march/model coordinates into a centered,
    // gravity-aligned room coordinate system. This lets the room be translated
    // and yaw-rotated independently of the AR session origin. Open faces extend
    // to infinity. 0 = off, 1 = Match Space (closed box),
    // 2 = Ceiling Open (walls + floor), 3 = Walls Open (floor + ceiling only).
    int boundToSpaceMode;
    vector_float3 boundSpaceSize;       // full room size, meters (w, h, d)
    // Room-derived ambient: 0 = off, 1 = full. Scales a contact-occlusion term
    // computed from proximity/facing to the room's closed faces, so surfaces
    // near the bounded room's walls/floor/ceiling read as ambiently shadowed
    // by the room. Only meaningful while boundToSpaceMode != 0.
    float boundAmbientStrength;
    matrix_float4x4 modelToBoundSpaceMatrix; // march/model space → centered room meters

    SceneFieldParams sceneFields;       // scene-level SDF objects

    // Model-space center of the Bounding Shape clip test (default 0). The Linear
    // Rail translates the whole model (camera+fractal+shape) via the model
    // matrix; this cancels the rail's translation for the shape ONLY, pinning the
    // shape in place so content slides through it. Zero when the rail is off.
    vector_float3 boundingShapeCenter;

    AtmosphereEffectUniforms atmosphereEffect;

    FoldSeamUniforms foldSeams;

    // 1 = diagnostic view: the fragment shader outputs the primary march's
    // distance-evaluation count as a heatmap instead of the shaded image.
    // Appended last so no other field's offset or bake word moves.
    int marchHeatmapEnabled;
} Uniforms;

typedef struct
{
    Uniforms uniforms[2];
} UniformsArray;

// === MARCH GUIDE (frame-to-frame warm start) ===
// Each frame the fragment shader records, per 4×4-pixel cell, the shortest
// distance any of the cell's rays travelled through open space. The next frame
// starts its rays there instead of at the camera. See Shaders/Temporal/MarchGuide.h.
// Per buffer: one pyramid per eye, each followed by two words (the camera
// clearance, then the compositor's overflow flag).
#define kMarchGuideCellShift 2          // level-0 cell = 4×4 pixels
#define kMarchGuideNoData 0xffffffffu   // cell no ray wrote (cleared value)
typedef struct
{
    matrix_float4x4 previousViewProjection; // model space → clip of the frame that wrote the read pyramid
    vector_float3 previousCameraPosition;   // model space
    float cellsPerRadian;       // level-0 cells crossed per radian of ray direction, worst case over the frustum
    vector_float4 tangentMap;   // previous frame: view-plane tangent = ndc.xy * .xy + .zw
    float cellsPerTangent;      // level-0 cells per unit of view-plane tangent (the larger axis)
    vector_float2 extentCells;  // previous render target size in level-0 cells (fractional)
    uint32_t readEnabled;       // 0 = no usable previous frame; rays start cold
    uint32_t sideX;             // level-0 pyramid size in cells (powers of two), same for read and write
    uint32_t sideY;
    uint32_t levelCount;        // pyramid levels (level L is sideX >> L by sideY >> L)
    uint32_t cameraClearanceOffset; // word after the last level: distance field at the camera (min of the sparse samples)
} MarchGuideParams;

typedef struct
{
    uint32_t sourceOffset;      // word offset of the level being reduced
    uint32_t destinationOffset; // word offset of the next level
    uint32_t destinationSideX;  // size of the next level in cells
    uint32_t destinationSideY;
    uint32_t holesPoison;       // 1 = a destination cell with any unwritten source cell stays unwritten (compositor)
} MarchGuideReduceParams;

// Compositor (visionOS) renderer: one guide per eye, both in the same pair of
// buffers. Cells are indexed by ray direction through the eye's own
// view-projection instead of by fragment position, because fragment positions
// there are foveated physical pixels whose layout follows gaze.
#define kMarchGuideMaxSplat 8           // most cells per axis one fragment may write
typedef struct
{
    MarchGuideParams guide;         // read side, as in the viewport; offsets are relative to cellsOffset
    matrix_float4x4 viewProjection; // this frame, model space → clip: the grid this frame's cells are written through
    vector_float2 tangentPerCell;   // view-plane tangent units spanned by one level-0 cell, per axis
    uint32_t cellsOffset;           // word offset of this eye's pyramid in the read and write buffers
    uint32_t overflowOffset;        // relative: set by any fragment too large to write all the cells it covers
} MarchGuideEyeParams;

typedef struct
{
    MarchGuideEyeParams eyes[2];    // indexed by amplification id
} MarchGuideStereoParams;

// === FOVEATED UPSCALE (visionOS low-resolution scene pass) ===
// With `enabled` set, the compositor entry points draw a fullscreen triangle
// into a low-resolution target that has NO rasterization rate map, and each
// fragment rebuilds the eye ray a direct render would have had at the same
// PHYSICAL pixel of the system map. See Rendering/FoveatedUpscale.swift, which
// fills this and holds the CPU reference of the decode.
// Every user of `vertexShader` / `fragmentShader` binds both buffers; zeroed
// parameters (enabled = 0) leave the shaders on their usual path.
typedef struct
{
    matrix_float3x3 basis;          // ray direction (model space, not normalised) = basis * (ndc.x, ndc.y, 1)
    vector_float2 factor;           // physical pixels per low-res texel, per axis
    vector_float2 physicalSize;     // the eye's physical region of the system map
    vector_float2 viewportOrigin;   // the view's screen-space viewport (logical pixels of the map)
    vector_float2 viewportSize;
    vector_float2 lutStep;          // physical pixels between table knots
    vector_uint2 lutOffset;         // first knot of the X table, of the Y table (floats from the binding)
    vector_uint2 lutCount;          // knots per table
    uint32_t enabled;
    uint32_t colorEncoding;         // kFoveatedUpscaleEncoding*: how the pass stores rgb (alpha is never encoded)
} FoveatedUpscaleEyeParams;

typedef struct
{
    FoveatedUpscaleEyeParams eyes[2];   // indexed by amplification id
} FoveatedUpscaleParams;

// FoveatedUpscaleEyeParams.colorEncoding / FoveatedUpscaleLandingParams.colorEncoding.
#define kFoveatedUpscaleEncodingNone 0          // stored as shaded (the format itself is perceptual)
#define kFoveatedUpscaleEncodingSquareRoot 1    // sign(c) * sqrt(|c|); see foveatedUpscaleEncodeColor

// Landing pass (Shaders/Post/MetalFXResolve.h): one eye of the low-resolution
// image written back to the physical pixels it stands for.
typedef struct
{
    vector_float2 factor;       // physical pixels per low-res texel
    vector_float2 contentSize;  // low-res texels that stand for the eye's physical region
    uint32_t eye;               // slice of the low-res and reconstructed arrays
    uint32_t spatial;           // 1 = colour from the reconstructed array, 0 = bilinear from low-res
    uint32_t colorEncoding;     // kFoveatedUpscaleEncoding* of both arrays
    uint32_t packed;            // 1 = the periphery is packed (Rendering/FoveatedPeriphery.swift)
    float edgeDensity;          // packed pixels per physical pixel at the edge
    vector_float2 packingHalf;  // distance from the centre past which the density is edgeDensity
    // The scene's edge outline, drawn here on physical pixels: x = window
    // radius (0 = off), y = strength, z = threshold, w = softness.
    vector_float4 edge;
    // Per axis: centre (physical), origin (packed), clear radius, falloff length.
    vector_float4 packingX;
    vector_float4 packingY;
} FoveatedUpscaleLandingParams;

#ifdef __METAL_VERSION__
static_assert(sizeof(FoveatedUpscaleParams) == 224,
              "FoveatedUpscaleParams layout changed: FoveatedUpscale.swift fills it field for field");
static_assert(sizeof(FoveatedUpscaleLandingParams) == 96,
              "FoveatedUpscaleLandingParams layout changed");

// How the low-resolution pass stores colour (FoveatedUpscale.ColorEncoding).
// The spatial scaler reconstructs edges well only on perceptually spaced
// values: run on linear light it barely differs from a bilinear filter, and
// its HDR mode overshoots and compresses highlights (16 comes back as 15.5,
// 100 as 84). Formats that hold linear light therefore store the square root,
// which costs nothing to invert, has no upper limit (so values above 1 come
// back as they went in) and keeps the sign, so nothing turns into NaN.
// The scene fragment encodes, the landing fragment decodes each texel it reads
// before using it: filtering, the range clamp and the silhouette blend all
// work on linear values, as they do for formats that need no encoding.
// FoveatedUpscale.encoded / decoded are the same arithmetic on the CPU.
static inline float3 foveatedUpscaleEncodeColor(float3 color, uint encoding)
{
    if (encoding != kFoveatedUpscaleEncodingSquareRoot) { return color; }
    return metal::sign(color) * metal::sqrt(metal::abs(color));
}

static inline float3 foveatedUpscaleDecodeColor(float3 stored, uint encoding)
{
    if (encoding != kFoveatedUpscaleEncodingSquareRoot) { return stored; }
    return stored * metal::abs(stored);
}

// Size gates (TECH_DEBT.md #8d): these structs live in the constant address
// space (not by-value), so the concern is growth awareness + keeping the
// Swift/Metal layout in lockstep — growing one is fine, but must be a
// conscious act. If you added a field on purpose, bump the bound in the same
// commit. EmbeddedMetalSources.swift is regenerated automatically. The by-value
// FractalParams gate lives next to its definition in Shaders.metal.
// 2026-07-05: Uniforms +48 B — DistanceCacheParams (fractal distance cache,
// Mac fragment path), 1936 → 1984.
// 2026-07-06: both +16 B — boundingShapeCenter (vector_float3) so the Linear
// Rail moves content INSIDE a pinned Bounding Shape instead of dragging the
// shape along, 1984 → 2048 bound.
// 2026-07-26: both +272 B — eight fixed scene-SDF records. The hot
// FractalParams struct is unchanged; records sit behind a SceneFieldParams
// pointer.
// 2026-11-12: +192 B — independent surface effect parameter bank and selectors.
// 2026-11-26: -48 B — DistanceCacheParams removed with the distance cache.
// 2026-11-27: -32 B — the never-shown spring blob overlay's fields removed.
// 2026-12-19: +192 B — custom atmosphere effect parameter bank and mode.
// 2026-12-19: +32 B — glowing fold seams (colour, intensity, sharpness, depth).
// 2026-12-24: +928 B — the primitive repeat holds a record for each of its
// eight levels (mirrors, placement, shape, operator, colour), 2448 → 3376.
static_assert(sizeof(Uniforms) <= 3392,
              "Uniforms grew — bump this bound consciously (TECH_DEBT.md #8d)");
static_assert(sizeof(FormulaParams) <= 176,
              "FormulaParams grew — bump this bound consciously (TECH_DEBT.md #8d)");
#endif

#endif /* ShaderTypes_h */
