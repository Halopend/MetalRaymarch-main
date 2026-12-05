# Threshold — Architecture UML

A UML class-diagram view of the Threshold fractal raymarching app, organized by subsystem.
Diagrams use [Mermaid](https://mermaid.js.org/) and render natively on GitHub.

### Notation legend

| Arrow | UML meaning | Reads as |
|-------|-------------|----------|
| `A *-- B` | composition | A **owns** B (strong, lifetime-bound) |
| `A o-- B` | aggregation | A **holds** B (shared / collection) |
| `A ..> B` | dependency | A **uses / calls** B |
| `B ..\|> A` | realization | B **implements protocol** A |
| `B --\|> A` | inheritance | B **subclasses** A |

Stereotypes (`<<actor>>`, `<<protocol>>`, `<<struct>>`, `<<enum>>`, `<<singleton>>`) mark the Swift kind.

---

## 1. System overview

`AppModel` is the `@MainActor @Observable` hub: it owns every subsystem and wires render-thread
callbacks (`handlers`) into the `Renderer` actor. Data flows **input → parameters → render → UI**.

```mermaid
classDiagram
    direction TB

    class AppModel {
        <<@MainActor @Observable>>
        +renderSettings: RenderSettings
        +parameterPipeline: ParameterPipeline
        +gestureController: GestureController
        +animationManager: AnimationManager
        +musicService: MusicService
        +audioAnalyzer: AudioAnalyzer
        +presetManager: PresetManager
        +renderMetrics / handTrackingState
        +handlers ..> Renderer
    }

    class Renderer { <<actor>> }
    class RaymarchRenderView { <<SwiftUI bridge>> }
    class ParameterPipeline
    class RenderSettings { <<authoritative state>> }
    class GestureController
    class AnimationManager
    class MusicReactiveEngine
    class AudioAnalyzer
    class MusicService
    class PresetManager
    class StorageLocation { <<singleton — local/iCloud root>> }
    class FormulaCatalog { <<coherent formula definitions>> }

    AppModel *-- RenderSettings
    AppModel *-- ParameterPipeline
    AppModel *-- GestureController
    AppModel *-- AnimationManager
    AppModel *-- MusicService
    AppModel *-- AudioAnalyzer
    AppModel *-- PresetManager
    AppModel ..> StorageLocation : mode switch + merge
    AppModel ..> Renderer : sets handlers

    RaymarchRenderView ..> AppModel
    RaymarchRenderView *-- Renderer

    GestureController ..> ParameterPipeline : dispatchGesture
    MusicReactiveEngine ..> ParameterPipeline : dispatchAudio
    MusicReactiveEngine ..> AudioAnalyzer : reads bands
    AnimationManager ..> RenderSettings : applyKeyframe (immediate)
    ParameterPipeline ..> RenderSettings : writes (smoothed)
    Renderer ..> RenderSettings : reads per frame
    GestureController ..> FormulaCatalog : descriptor lookup
```

**Three platform entry points** each create one `AppModel`:

```mermaid
classDiagram
    direction LR
    class MetalProjectTestApp { <<visionOS @main — multi-window + ImmersiveSpace>> }
    class ThresholdMacApp { <<macOS — single window>> }
    class ThresholdiOSApp { <<iOS — inspector layout>> }
    class AppModel
    class ContentView { <<root UI — Fractal/Coloring/Effects/Animate/Gestures/Settings tabs>> }

    MetalProjectTestApp *-- AppModel
    ThresholdMacApp *-- AppModel
    ThresholdiOSApp *-- AppModel
    MetalProjectTestApp ..> ContentView
    ThresholdMacApp ..> ContentView
    ThresholdiOSApp ..> ContentView
    ContentView ..> AppModel : @Environment
```

---

## 2. Rendering subsystem

`Renderer` is an `actor` split across many `Renderer*.swift` extensions in `Rendering/Core/`. It runs
on a dedicated thread (`RendererTaskExecutor`). The SwiftUI bridge
(`RaymarchRenderView` + `Coordinator`) connects the Mac/iOS viewport renderer to the view hierarchy.

Upscaling is split by platform:

- **Mac/iOS viewport** — `RaymarchRenderView`'s renderer owns a `ViewportSpatialUpscaler` and a
  `ViewportTemporalUpscaler` (plain 2D MetalFX scalers with a small pool of built passes).
- **visionOS** — the foveated spatial upscale, controlled by the `visionUpscaleScale` setting
  (1.0 = off, the default; options 0.75 / 0.67 / 0.5). `FoveatedUpscale` is the GPU-free planner
  (eligibility, entry sizes, per-frame `FramePlan`, the per-eye physical→screen table).
  `StereoSpatialUpscaler` owns a pool of entries (low-resolution colour/depth arrays, a
  reconstruction output, one `MTLFXSpatialScaler` per eye), built off the render thread.
  `FoveatedUpscale.encodeScenePass` raymarches into the low-resolution target with no rasterization
  rate map attached; the shader decodes each pixel's physical position to a screen position through
  the per-eye table. `FoveatedUpscaleLanding` writes colour and depth into the drawable's physical
  region. Where MetalFX is unavailable (simulators) entries are built without scalers and the
  landing filters bilinearly.
  `FoveatedUpscaleDriver` (`FoveatedUpscaleFrame.swift`) strings one frame together and is what
  `Renderer` owns: it holds the `StereoSpatialUpscaler` pool, the planner state, the per-slot
  parameter buffers and the landing pipeline, and runs `prepare` → `encode` → `finishFrame`.
  `Renderer` only translates its `LayerRenderer.Drawable` into `FoveatedUpscale.Inputs`, builds the
  landing pipeline, and draws its ordinary direct pass whenever the driver returns no frame.
  `finishFrame` returns a `Report` whose `transient` and `resetCostModel` flags come from the
  driver's `PathTracker`; `Renderer` forwards them to the frame-budget governor, so stand-in frames
  stay out of its cost model and a change of drawn path or scale resets it.
  Failure handling: a failed entry build is refused for 5 s and then retried
  (`StereoSpatialUpscaler`); a failed landing pipeline build empties the pool until a retry
  installs one (`FoveatedUpscaleDriver.landingFailed`). A benchmark sweep forces the upscale off
  through `RenderSettings.visionUpscaleForcedOff`, which also overrides `THRESHOLD_VISION_UPSCALE`.

```mermaid
classDiagram
    direction TB

    class RaymarchRenderView { <<NS/UIViewRepresentable>> }
    class Coordinator { <<MTKViewDelegate>> }
    class Renderer {
        <<actor>>
        device, commandQueue
        pipelineCache
        computePipelineCache
        temporalDepthTextures
    }
    class RendererTaskExecutor {
        <<TaskExecutor>>
        dedicated render Thread
    }
    class UIUpdateCoordinator { <<Sendable>> }
    class ParameterUpdateCoordinator { <<Sendable>> }
    class FoveatedUpscale {
        <<enum>>
        planFrame() FramePlan
        encodeScenePass()
    }
    class FoveatedUpscaleDriver {
        prepare() Frame?
        encode() Encoded
        finishFrame() Report
        PathTracker (governor signals)
    }
    class StereoSpatialUpscaler {
        entries[] (pooled)
        MTLFXSpatialScaler per eye
    }
    class FoveatedUpscaleLanding { <<enum>> }
    class ViewportSpatialUpscaler
    class ViewportTemporalUpscaler
    class BuddhabrotRenderer
    class TiltMotionSensor { <<protocol>> }
    class MacMotionSensor
    class IOSTiltMotionSensor

    RaymarchRenderView *-- Coordinator
    Coordinator ..> Renderer
    Coordinator ..> AppModel
    Coordinator ..> TiltMotionSensor

    Renderer *-- UIUpdateCoordinator
    Renderer *-- ParameterUpdateCoordinator
    Renderer ..> RendererTaskExecutor : runs on
    Renderer *-- FoveatedUpscaleDriver : visionOS
    Renderer ..> FoveatedUpscale : inputs / eligibility / bindDisabled
    Renderer ..> FoveatedUpscaleLanding : buildPipeline / makeDepthState
    FoveatedUpscaleDriver *-- StereoSpatialUpscaler
    FoveatedUpscaleDriver ..> FoveatedUpscale : planFrame + encodeScenePass
    FoveatedUpscaleDriver ..> FoveatedUpscaleLanding : encode
    StereoSpatialUpscaler ..> FoveatedUpscale : carries out FramePlan
    FoveatedUpscaleLanding ..> StereoSpatialUpscaler : reads Entry
    Renderer ..> BuddhabrotRenderer : optional volume path

    Coordinator ..> ViewportSpatialUpscaler : Mac/iOS renderer
    Coordinator ..> ViewportTemporalUpscaler : Mac/iOS renderer
    UIUpdateCoordinator ..> AppModel : batched FPS/metrics
    ParameterUpdateCoordinator ..> AppModel : batched anim/audio

    MacMotionSensor ..|> TiltMotionSensor
    IOSTiltMotionSensor ..|> TiltMotionSensor
```

---

## 3. Parameters & state subsystem

The heart of the app. A **two-path dispatch** model: UI sliders flow through per-parameter
`FloatParameterNode` layer stacks; gesture/audio/animation flow through the
`ParameterOperationDispatcher`'s core/formula stacks. Both resolve into `RenderSettings`, the single
lock-protected authority the renderer reads each frame.

```mermaid
classDiagram
    direction TB

    class ParameterPipeline {
        +dispatchUI()
        +dispatchGesture()
        +dispatchAudio()
    }
    class ParameterOperationDispatcher {
        <<@unchecked Sendable>>
        coreStacks / formulaStacks
        priority conflict resolution
    }
    class ParameterOperation { <<struct>> }
    class ParameterTargetID { <<enum — routing keys>> }

    class ParameterNodeRegistry {
        <<singleton>>
        coreNodes / effectNodes
        formulaBatches
    }
    class AnyParameterNodeBase { <<abstract>> }
    class FloatParameterNode
    class BoolParameterNode
    class ParameterLayerStack {
        <<struct>>
        ui / gesture / system / precompute / music
    }

    class RenderSettings {
        <<@unchecked Sendable>>
        os_unfair_lock
        ~80 live params
    }
    class RenderSettingsSnapshot { <<struct — immutable>> }
    class SettingsPersistence { <<enum — JSON per domain>> }
    class ModuleRegistry { <<enum — preset module routing>> }

    ParameterPipeline *-- ParameterOperationDispatcher
    ParameterOperationDispatcher ..> ParameterOperation
    ParameterOperation ..> ParameterTargetID
    ParameterOperationDispatcher ..> ParameterNodeRegistry : ranges/strategy
    ParameterOperationDispatcher ..> RenderSettings : writes

    FloatParameterNode --|> AnyParameterNodeBase
    BoolParameterNode --|> AnyParameterNodeBase
    ParameterNodeRegistry o-- FloatParameterNode
    ParameterNodeRegistry o-- BoolParameterNode
    FloatParameterNode *-- ParameterLayerStack

    RenderSettings ..> RenderSettingsSnapshot : snapshot per frame
    RenderSettings ..> SettingsPersistence : load/save
    ModuleRegistry ..> RenderSettings : apply module block
```

Config domains are `Codable` value types persisted by `SettingsPersistence`, hydrated into
`RenderSettings`:

```mermaid
classDiagram
    direction LR
    class SettingsPersistence { <<enum>> }
    class GeometryConfig { <<struct>> }
    class ColorConfig { <<struct>> }
    class LightingConfig { <<struct>> }
    class QualityConfig { <<struct>> }
    class DisplayConfig { <<struct>> }
    class AudioReactiveConfig { <<struct>> }
    class GestureConfig { <<struct>> }
    class SafetyBubbleConfig { <<struct>> }

    SettingsPersistence ..> GeometryConfig
    SettingsPersistence ..> ColorConfig
    SettingsPersistence ..> LightingConfig
    SettingsPersistence ..> QualityConfig
    SettingsPersistence ..> DisplayConfig
    SettingsPersistence ..> AudioReactiveConfig
    SettingsPersistence ..> GestureConfig
    SettingsPersistence ..> SafetyBubbleConfig
```

Presets persist a whole scene; v2 adds typed module blocks routed by `ModuleRegistry`:

```mermaid
classDiagram
    direction LR
    class PresetManager { <<@MainActor @Observable>> }
    class FractalPreset { <<struct Codable>> }
    class ModuleParamBlock { <<struct>> }
    class ParamValue { <<enum>> }
    class StorageLocation { <<singleton — local/iCloud root>> }
    class BackupMerge { <<enum — newestWins>> }

    PresetManager o-- FractalPreset
    FractalPreset o-- ModuleParamBlock : modules[ModuleKey]
    ModuleParamBlock o-- ParamValue
    PresetManager ..> StorageLocation : activeRoot / folder watch
    AppModel ..> BackupMerge : newestWins on mode switch
```

> Storage was refactored (2026-07): the old `ICloudBackupManager` blob-backup path
> was deleted. `StorageLocation.shared` resolves the active local/iCloud folder root
> (`StorageMode`), the preset/animation folders ARE the store, and `BackupMerge.newestWins`
> reconciles on a mode switch (`AppModel.switchStorageMode`).

---

## 4. Formulas subsystem

`FormulaCatalog` owns immutable bundled parameter schemas and one mutex-owned
custom registration. Each `FormulaDefinition` publishes parameters, type metadata,
and revision together. `FractalTypeDescriptor` is a compiler-checked `Sendable`
value; built-in definitions are data and custom definitions derive from the
embedded formula contract. Parameter batches retain the exact definition they
were built from, including their invalidation token.

```mermaid
classDiagram
    direction TB
    class FormulaCatalog {
        <<Sendable singleton>>
        immutable bundled schemas
        Mutex custom registration
        definition(for type)
        registerEphemeral(formula)
    }
    class FormulaDefinition {
        <<Sendable struct>>
        type
        parameters
        metadata
        registrationToken
        buildParams()
    }
    class FractalTypeDescriptor {
        <<Sendable struct>>
        identity and capability values
        quality and camera policy
        fallback parameters
        gesture bindings
    }
    class FormulaDescriptor { <<Sendable struct Codable>> }
    class EmbeddedFormula { <<struct Codable>> }
    class FractalModelType { <<enum Int32 Codable>> }
    class ParameterNodeRegistry { <<Sendable singleton>> }
    class ParameterNodeBatch { <<Sendable struct>> }
    class RenderSettings

    FormulaCatalog o-- FormulaDefinition
    FormulaDefinition *-- FractalTypeDescriptor
    FormulaDefinition *-- FormulaDescriptor
    EmbeddedFormula ..> FormulaCatalog : registers one definition
    FractalModelType ..> FormulaCatalog : metadata and defaults
    ParameterNodeRegistry ..> FormulaCatalog : captures definition
    ParameterNodeBatch *-- FormulaDefinition
    ParameterNodeRegistry o-- ParameterNodeBatch
    RenderSettings ..> FormulaDefinition : type switch snapshot
```

---

## 5. Gestures subsystem

`GestureController` (`@MainActor`) owns every engine, pulls ARKit hand data each frame, and dispatches
recognized operations to `ParameterPipeline`. `GestureArbitrationEngine` resolves one-hand vs two-hand
conflicts.

```mermaid
classDiagram
    direction TB

    class GestureController { <<@MainActor>> }
    class GestureArbitrationEngine { <<stateless arbiter>> }
    class SingleHandDragEngine
    class TwoHandScalarGestureEngine
    class TwoPointGrabEngine
    class PerFingerTapGestureEngine
    class MenuToggleGestureEngine
    class HandTrackingState { <<@Observable>> }
    class GrabZoomMapping { <<struct>> }
    class GestureSensitivityStore { <<singleton>> }

    GestureController *-- GestureArbitrationEngine
    GestureController *-- SingleHandDragEngine
    GestureController *-- TwoHandScalarGestureEngine
    GestureController *-- TwoPointGrabEngine
    GestureController *-- PerFingerTapGestureEngine
    GestureController *-- MenuToggleGestureEngine
    GestureController ..> HandTrackingState
    GestureController ..> ParameterPipeline : dispatchGesture
    GestureController ..> FormulaCatalog : gesture ranges
    GestureController ..> GestureSensitivityStore
    TwoPointGrabEngine *-- GrabZoomMapping
```

---

## 6. Audio & animation subsystems

Music backends sit behind the `MusicServiceProvider` protocol (adapter pattern).
`AudioAnalyzer` does FFT + spectral-flux onset detection; `MusicReactiveEngine` converts band levels
into additive parameter offsets. `AnimationManager` plays keyframed scenes, writing immediate values
into `RenderSettings`. Audio (additive) and animation (base) compose.

```mermaid
classDiagram
    direction TB

    class MusicService { <<@MainActor @Observable — registry>> }
    class MusicServiceProvider { <<protocol>> }
    class AppleMusicServiceAdapter
    class AppleMusicManager { <<MediaPlayer binding>> }
    class AudioAnalyzer { <<FFT + onset>> }
    class SystemAudioTapCapture { <<ScreenCaptureKit, macOS>> }
    class MusicReactiveEngine { <<per-frame band → offset>> }

    class AnimationManager { <<@MainActor @Observable>> }
    class AnimationScene { <<struct Codable>> }
    class AnimationKeyframe { <<struct Codable>> }
    class SongAttachment { <<struct>> }

    MusicService o-- MusicServiceProvider
    AppleMusicServiceAdapter ..|> MusicServiceProvider
    AppleMusicServiceAdapter *-- AppleMusicManager
    SystemAudioTapCapture ..> AudioAnalyzer : ingestExternalBuffer
    MusicReactiveEngine ..> AudioAnalyzer : reads bands
    MusicReactiveEngine ..> ParameterPipeline : dispatchAudio

    AnimationManager o-- AnimationScene
    AnimationScene o-- AnimationKeyframe
    AnimationScene o-- SongAttachment
    AnimationManager ..> RenderSettings : applyKeyframe
    SongAttachment ..> MusicService : play w/ fallback
```

---

## Cross-cutting data flow

```
Input (gesture / tilt / tap)
        │  dispatchGesture
        ▼
ParameterPipeline ──► ParameterOperationDispatcher ──► RenderSettings ◄── reads ── Renderer ──► GPU
        ▲                                                   ▲
        │ dispatchAudio                                     │ applyKeyframe (immediate)
MusicReactiveEngine ◄── bands ── AudioAnalyzer        AnimationManager
        ▲                                                   ▲
   SystemAudioTapCapture / AppleMusicManager           AnimationScene/Keyframe

Renderer ──► UIUpdateCoordinator ──► AppModel.renderMetrics ──► SwiftUI (ContentView)
```
