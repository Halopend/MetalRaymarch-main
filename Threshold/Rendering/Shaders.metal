// Shader library assembly. Header modules deliberately compile as one Metal
// translation unit so static builds and runtime custom formulas share entry points.
// Keep the formula include marker here: CustomShaderCompiler inserts user formulas
// between the configuration/ABI preamble and the rendering implementation.
#include "Shaders/Common/ShaderConfig.h"
#include "Shaders/Common/BakedUniformFields.h"

// Must follow function constants: formula headers reference FC_* declarations.
#include "../Formulas/FractalFormulas.h"

#include "Shaders/Common/ShaderIO.h"
#include "Shaders/Rendering/VertexShaders.h"
#include "Shaders/Common/ShaderMath.h"
#include "Shaders/Common/FractalCommon.h"
#include "Shaders/Common/SpaceWarpJacobian.h"
#include "Shaders/Common/Color.h"
#include "Shaders/Rendering/SceneRaymarch.h"
#include "Shaders/Post/PostEffects.h"
#include "Shaders/Rendering/Lighting.h"
#include "Shaders/Rendering/SimpleLighting.h"
#include "Shaders/Rendering/FragmentRaymarch.h"
#include "Shaders/Temporal/MarchGuide.h"
#include "Shaders/Rendering/FragmentShaders.h"
#ifndef THRESHOLD_FRAGMENT_ONLY
#include "Shaders/Post/MetalFXResolve.h"
#include "Shaders/Temporal/MotionVectors.h"
#include "Shaders/Temporal/FrameWarp.h"
#include "Shaders/Overlays/SpatialRadialMenu.h"
#include "Shaders/Overlays/TransformGroupPreview.h"
#endif
