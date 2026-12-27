//
//  ParameterCatalog.swift
//  Threshold
//
//  Canonical parameter registry for routed core/effect/space controls.
//
//  Authors one `ParameterDescriptor` per routed control. Runtime nodes,
//  dispatcher bindings, gesture lists, and music metadata derive from these
//  descriptors; ControlCatalog supplies their shared static presentation/range
//  values. The descriptor is a non-Codable runtime facade and is never serialized.
//

import Foundation

// MARK: - Authored facets

/// Gesture-binding classification. `tripletGroupKey` groups xyz axes (consumed by a
/// later slice; nil for scalars).
struct GestureFacet: Sendable {
    let isMappable: Bool
    let tripletGroupKey: String?
    /// True when this scalar should appear in the finger-binding menu as a 1-D drag
    /// target. False for gesture-mappable scalars already reachable via a dedicated
    /// core gesture (fractalScale via orbit/zoom, colorMix), to avoid a duplicate
    /// entry. (Grafted from the class-branch design; drives gestureBindableCoreParameters.)
    let surfacesAsScalarGesture: Bool

    init(isMappable: Bool, tripletGroupKey: String? = nil, surfacesAsScalarGesture: Bool = false) {
        self.isMappable = isMappable
        self.tripletGroupKey = tripletGroupKey
        self.surfacesAsScalarGesture = surfacesAsScalarGesture
    }
}

/// Feature-enablement gate. Reuses the `FractalTypeDescriptor.supports` shape.
enum ParameterCapability: Sendable {
    case universal
    case requires(@Sendable (FractalModelType) -> Bool)

    func isAvailable(_ type: FractalModelType) -> Bool {
        switch self {
        case .universal: return true
        case .requires(let predicate): return predicate(type)
        }
    }
}

/// UI-path binding. `@MainActor` because it reads/writes the MainActor-isolated
/// `ControlStateStore`; only ever invoked on the cache dispatch path.
struct UIBinding: Sendable {
    let read: @MainActor @Sendable (ControlStateStore) -> Float
    let write: @MainActor @Sendable (ControlStateStore, Float) -> Void
    let persists: Bool
    /// Native controls stage observable values, then commit through onChange.
    /// Command surfaces use `write` to perform both steps synchronously.
    let stage: @MainActor @Sendable (ControlStateStore, Float) -> Void
    let commit: @MainActor @Sendable (ControlStateStore) -> Void

    init(read: @escaping @MainActor @Sendable (ControlStateStore) -> Float,
         write: @escaping @MainActor @Sendable (ControlStateStore, Float) -> Void,
         persists: Bool,
         stage: (@MainActor @Sendable (ControlStateStore, Float) -> Void)? = nil,
         commit: (@MainActor @Sendable (ControlStateStore) -> Void)? = nil) {
        self.read = read
        self.write = write
        self.persists = persists
        self.stage = stage ?? write
        self.commit = commit ?? { _ in }
    }

    static func cached(
        _ keyPath: @escaping @MainActor @Sendable () -> ReferenceWritableKeyPath<ControlStateStore, Float>,
        persists: Bool = true,
        commit: @escaping @MainActor @Sendable (ControlStateStore) -> Void
    ) -> Self {
        let stage: @MainActor @Sendable (ControlStateStore, Float) -> Void = { store, value in
            store[keyPath: keyPath()] = value
        }
        return Self(
            read: { $0[keyPath: keyPath()] },
            write: { store, value in stage(store, value); commit(store) },
            persists: persists, stage: stage, commit: commit
        )
    }
}

struct ControlPresentation: OptionSet, Codable, Hashable, Sendable {
    let rawValue: UInt16

    static let fullControls    = Self(rawValue: 1 << 0)
    static let quickToggles    = Self(rawValue: 1 << 1)
    static let radial2D        = Self(rawValue: 1 << 2)
    static let spatialRadial   = Self(rawValue: 1 << 3)
    static let controlFinder   = Self(rawValue: 1 << 4)
    static let gestureBinding  = Self(rawValue: 1 << 5)
    static let musicMapping    = Self(rawValue: 1 << 6)

    static let all: Self = [
        .fullControls, .quickToggles, .radial2D, .spatialRadial,
        .controlFinder, .gestureBinding, .musicMapping
    ]
}

enum ControlPlacement: Hashable, Sendable {
    case presented(
        route: AppRoute,
        section: String,
        order: Int,
        presentations: ControlPresentation
    )
    case internalOnly

    var route: AppRoute? {
        guard case .presented(let route, _, _, _) = self else { return nil }
        return route
    }

    var presentations: ControlPresentation {
        guard case .presented(_, _, _, let presentations) = self else { return [] }
        return presentations
    }
}

/// The vertically-integrated node: authored metadata (via `spec`) + routing +
/// capability + gesture + music + both binding pairs. Non-Codable; never serialized.
/// Intentionally NON-Equatable (holds closures); `spec` stays Equatable for the
/// validator's range checks.
struct ParameterDescriptor: Sendable, Identifiable {
    let spec: ControlSpec
    let placement: ControlPlacement
    let requiredPlatformCapabilities: PlatformCapability
    let capability: ParameterCapability
    let gesture: GestureFacet?
    let music: MusicFacet?
    let ui: UIBinding
    let settings: SettingsBinding

    var id: String { spec.id }
    var controlID: ControlID { spec.controlID }
}

struct ToggleDescriptor: Sendable, Identifiable {
    let controlID: ControlID
    let name: String
    let icon: String
    let placement: ControlPlacement
    let requiredPlatformCapabilities: PlatformCapability
    let isAvailable: @MainActor @Sendable (ControlStateStore) -> Bool
    let read: @MainActor @Sendable (ControlStateStore) -> Bool
    let write: @MainActor @Sendable (ControlStateStore, Bool) -> Void
    var id: ControlID { controlID }

    init(
        controlID: ControlID,
        name: String,
        icon: String,
        placement: ControlPlacement,
        requiredPlatformCapabilities: PlatformCapability,
        isAvailable: @escaping @MainActor @Sendable (ControlStateStore) -> Bool = { _ in true },
        read: @escaping @MainActor @Sendable (ControlStateStore) -> Bool,
        write: @escaping @MainActor @Sendable (ControlStateStore, Bool) -> Void
    ) {
        self.controlID = controlID
        self.name = name
        self.icon = icon
        self.placement = placement
        self.requiredPlatformCapabilities = requiredPlatformCapabilities
        self.isAvailable = isAvailable
        self.read = read
        self.write = write
    }
}

struct ActionDescriptor: Sendable, Identifiable {
    let controlID: ControlID
    let name: String
    let icon: String
    let placement: ControlPlacement
    let requiredPlatformCapabilities: PlatformCapability
    let command: AppCommand
    var id: ControlID { controlID }
}

enum SemanticControlDescriptor: Sendable, Identifiable {
    case scalar(ParameterDescriptor)
    case toggle(ToggleDescriptor)
    case action(ActionDescriptor)

    var id: ControlID {
        switch self {
        case .scalar(let descriptor): return descriptor.controlID
        case .toggle(let descriptor): return descriptor.controlID
        case .action(let descriptor): return descriptor.controlID
        }
    }

    var placement: ControlPlacement {
        switch self {
        case .scalar(let descriptor): return descriptor.placement
        case .toggle(let descriptor): return descriptor.placement
        case .action(let descriptor): return descriptor.placement
        }
    }

    var requiredPlatformCapabilities: PlatformCapability {
        switch self {
        case .scalar(let descriptor): return descriptor.requiredPlatformCapabilities
        case .toggle(let descriptor): return descriptor.requiredPlatformCapabilities
        case .action(let descriptor): return descriptor.requiredPlatformCapabilities
        }
    }

    func isAvailable(for fractalType: FractalModelType) -> Bool {
        guard case .scalar(let descriptor) = self else { return true }
        return descriptor.capability.isAvailable(fractalType)
    }
}

// MARK: - The authored catalog

/// The single authored surface for routed core/effect/space controls. Declaration
/// Declaration order matches `ControlCatalog.allSpecs`.
enum ParameterCatalog {

    static let routedDescriptors: [ParameterDescriptor] = [

        // MARK: Core geometry

        routedDescriptor(
            ControlCatalog.fractalScale,
            placement: .presented(route: .input(.parameters), section: "Geometry", order: 0, presentations: .all),
            gesture: GestureFacet(isMappable: true, tripletGroupKey: nil),
            ui: UIBinding.cached({ \.fractalScale },
                commit: { $0.commitFractalScale() })),

        routedDescriptor(
            ControlCatalog.colorMix,
            placement: .presented(route: .look(.mapping), section: "Gradient Mapping", order: 0, presentations: .all),
            gesture: GestureFacet(isMappable: true, tripletGroupKey: nil),
            ui: UIBinding.cached({ \.color.colorMix },
                commit: { $0.commitColorMix() })),

        routedDescriptor(
            ControlCatalog.iterations,
            placement: .presented(route: .quality(.tuning), section: "Render Budget", order: 0, presentations: [.fullControls, .radial2D, .spatialRadial, .controlFinder, .musicMapping]),
            capability: .requires { $0.usesFormulaIterations },
            gesture: GestureFacet(isMappable: false, tripletGroupKey: nil),
            ui: UIBinding(
                read: { Float($0.quality.baseFractalIterations) },
                write: { cache, v in
                    let rounded = Int(round(v)).clamped(to: ControlCatalog.iterations.allowedIntegerRange)
                    cache.quality.baseFractalIterations = rounded
                    cache.liveFractalIterations = rounded
                    cache.push(\.baseFractalIterations, value: rounded)
                },
                persists: true)),

        // MARK: Post-process effects

        routedDescriptor(
            ControlCatalog.glow,
            placement: .presented(route: .look(.atmosphere), section: "Atmosphere", order: 0, presentations: .all),
            gesture: GestureFacet(isMappable: false, tripletGroupKey: nil),
            ui: UIBinding.cached({ \.lighting.glowEffect.intensity },
                commit: { $0.commitGlowEffect() })),

        routedDescriptor(
            ControlCatalog.fog,
            placement: .presented(route: .look(.atmosphere), section: "Atmosphere", order: 2, presentations: .all),
            gesture: GestureFacet(isMappable: false, tripletGroupKey: nil),
            ui: UIBinding.cached({ \.lighting.fogEffect.intensity },
                commit: { $0.commitFogEffect() })),

        routedDescriptor(
            ControlCatalog.bloom,
            placement: .presented(route: .look(.atmosphere), section: "Atmosphere", order: 1, presentations: .all),
            gesture: GestureFacet(isMappable: false, tripletGroupKey: nil),
            ui: UIBinding.cached({ \.lighting.bloomEffect.strength },
                commit: { $0.commitBloomEffect() })),

        routedDescriptor(
            ControlCatalog.hueSpeed,
            placement: .presented(route: .look(.colorCycling), section: "Color Motion", order: 0, presentations: .all),
            gesture: GestureFacet(isMappable: false, tripletGroupKey: nil),
            ui: UIBinding.cached({ \.lighting.hueRotationEffect.speed },
                commit: { $0.commitHueRotationEffect() })),

        routedDescriptor(
            ControlCatalog.saturation,
            placement: .presented(route: .look(.lighting), section: "Color Grade", order: 0, presentations: .all),
            gesture: GestureFacet(isMappable: false, tripletGroupKey: nil),
            ui: UIBinding.cached({ \.color.colorSchemeSaturation },
                commit: { $0.commitColorSchemeSaturation() })),

        routedDescriptor(
            ControlCatalog.safetyBubbleRadius,
            placement: .presented(route: .shape(.space), section: "Safety", order: 0, presentations: .all),
            gesture: GestureFacet(isMappable: false, tripletGroupKey: nil),
            ui: UIBinding.cached({ \.safetyBubble.radius },
                commit: { $0.commitSafetyBubbleRadius() })),

        // Gradient phase offset ("Color Offset"). Committed through
        // `commitGradientOffset`, which routes the layer stack like saturation.
        routedDescriptor(
            ControlCatalog.gradientOffset,
            placement: .presented(route: .look(.mapping), section: "Gradient Mapping", order: 1, presentations: .all),
            gesture: GestureFacet(isMappable: false, tripletGroupKey: nil),
            ui: UIBinding.cached({ \.color.gradientState.gradient.offset },
                commit: { $0.commitGradientOffset() })),

        // Fold seams and the first Kaleidoscope layer: music- and finder-reachable;
        // their sliders live in Mapping and in the layer's card.
        routedDescriptor(
            ControlCatalog.foldSeamIntensity,
            placement: .presented(route: .look(.mapping), section: "Fold Seams", order: 0, presentations: [.fullControls, .controlFinder, .gestureBinding, .musicMapping]),
            gesture: GestureFacet(isMappable: false, tripletGroupKey: nil),
            ui: UIBinding.cached({ \.lighting.foldSeamEffect.intensity },
                commit: { $0.commitFoldSeamEffect() })),

        routedDescriptor(
            ControlCatalog.foldSeamSharpness,
            placement: .presented(route: .look(.mapping), section: "Fold Seams", order: 1, presentations: [.fullControls, .controlFinder, .gestureBinding, .musicMapping]),
            gesture: GestureFacet(isMappable: false, tripletGroupKey: nil),
            ui: UIBinding.cached({ \.lighting.foldSeamEffect.sharpness },
                commit: { $0.commitFoldSeamEffect() })),

        routedDescriptor(
            ControlCatalog.kaleidoscopeSegments,
            placement: .presented(route: .look(.grading), section: "Kaleidoscope", order: 0, presentations: [.fullControls, .controlFinder, .gestureBinding, .musicMapping]),
            gesture: GestureFacet(isMappable: false, tripletGroupKey: nil),
            ui: UIBinding.cached({ \.lighting.kaleidoscopeSegments },
                commit: { $0.commitFilterLayers() })),

        routedDescriptor(
            ControlCatalog.kaleidoscopeRotation,
            placement: .presented(route: .look(.grading), section: "Kaleidoscope", order: 1, presentations: [.fullControls, .controlFinder, .gestureBinding, .musicMapping]),
            gesture: GestureFacet(isMappable: false, tripletGroupKey: nil),
            ui: UIBinding.cached({ \.lighting.kaleidoscopeRotation },
                commit: { $0.commitFilterLayers() })),

        routedDescriptor(
            ControlCatalog.kaleidoscopeSpin,
            placement: .presented(route: .look(.grading), section: "Kaleidoscope", order: 2, presentations: [.fullControls, .controlFinder, .gestureBinding, .musicMapping]),
            gesture: GestureFacet(isMappable: false, tripletGroupKey: nil),
            ui: UIBinding.cached({ \.lighting.kaleidoscopeSpin },
                commit: { $0.commitFilterLayers() })),

        routedDescriptor(
            ControlCatalog.kaleidoscopeCentreX,
            placement: .presented(route: .look(.grading), section: "Kaleidoscope", order: 3, presentations: [.fullControls, .controlFinder, .gestureBinding, .musicMapping]),
            gesture: GestureFacet(isMappable: false, tripletGroupKey: nil),
            ui: UIBinding.cached({ \.lighting.kaleidoscopeCentreX },
                commit: { $0.commitFilterLayers() })),

        routedDescriptor(
            ControlCatalog.kaleidoscopeCentreY,
            placement: .presented(route: .look(.grading), section: "Kaleidoscope", order: 4, presentations: [.fullControls, .controlFinder, .gestureBinding, .musicMapping]),
            gesture: GestureFacet(isMappable: false, tripletGroupKey: nil),
            ui: UIBinding.cached({ \.lighting.kaleidoscopeCentreY },
                commit: { $0.commitFilterLayers() })),

        routedDescriptor(
            ControlCatalog.godRaysIntensity,
            placement: .presented(route: .look(.grading), section: "God Rays", order: 0, presentations: [.fullControls, .controlFinder, .gestureBinding, .musicMapping]),
            gesture: GestureFacet(isMappable: false, tripletGroupKey: nil),
            ui: UIBinding.cached({ \.lighting.godRaysIntensity },
                commit: { $0.commitFilterLayers() })),

        routedDescriptor(
            ControlCatalog.godRaysDecay,
            placement: .presented(route: .look(.grading), section: "God Rays", order: 1, presentations: [.fullControls, .controlFinder, .gestureBinding, .musicMapping]),
            gesture: GestureFacet(isMappable: false, tripletGroupKey: nil),
            ui: UIBinding.cached({ \.lighting.godRaysDecay },
                commit: { $0.commitFilterLayers() })),

        routedDescriptor(
            ControlCatalog.godRaysLength,
            placement: .presented(route: .look(.grading), section: "God Rays", order: 2, presentations: [.fullControls, .controlFinder, .gestureBinding, .musicMapping]),
            gesture: GestureFacet(isMappable: false, tripletGroupKey: nil),
            ui: UIBinding.cached({ \.lighting.godRaysLength },
                commit: { $0.commitFilterLayers() })),

        routedDescriptor(
            ControlCatalog.iterationGlowIntensity,
            placement: .presented(route: .look(.atmosphere), section: "Atmosphere", order: 10, presentations: [.fullControls, .controlFinder, .gestureBinding, .musicMapping]),
            gesture: GestureFacet(isMappable: false, tripletGroupKey: nil),
            ui: UIBinding(
                read: { $0.renderSettings?.iterationGlowValue(0, default: ControlCatalog.iterationGlowIntensity.defaultValue) ?? ControlCatalog.iterationGlowIntensity.defaultValue },
                write: { cache, value in cache.setIterationGlowIntensity(value) },
                persists: true)),

        // MARK: Space transforms (cross-fractal)

        routedDescriptor(
            ControlCatalog.sphereProjectionBlend,
            placement: .presented(route: .shape(.transformations), section: "Sphere Projection", order: 0, presentations: .all),
            gesture: GestureFacet(isMappable: true, surfacesAsScalarGesture: true),
            ui: UIBinding.cached({ \.display.sphereProjectionBlend },
                commit: { $0.commitSphereProjection() })),

        routedDescriptor(
            ControlCatalog.sphereProjectionRadius,
            placement: .presented(route: .shape(.transformations), section: "Sphere Projection", order: 1, presentations: .all),
            gesture: GestureFacet(isMappable: true, surfacesAsScalarGesture: true),
            ui: UIBinding.cached({ \.display.sphereProjectionRadius },
                commit: { $0.commitSphereProjection() })),

        // Twist (built-in space warp): strength + xyz origin. Gesture-mappable but
        // NOT music-reactive (no MusicReactiveTarget case), so `music` is nil.
        routedDescriptor(
            ControlCatalog.spaceWarpStrength,
            placement: .presented(route: .shape(.transformations), section: "Transform Stack", order: 0, presentations: [.fullControls, .radial2D, .spatialRadial, .gestureBinding]),
            gesture: GestureFacet(isMappable: true, surfacesAsScalarGesture: true),
            ui: UIBinding(
                read: { $0.renderSettings?.spaceWarpStrength ?? 0 },
                write: { cache, v in cache.renderSettings?.spaceWarpStrength = v },
                persists: false)),

        routedDescriptor(
            ControlCatalog.spaceWarpOriginX,
            placement: .presented(route: .shape(.transformations), section: "Transform Stack", order: 1, presentations: [.fullControls, .radial2D, .spatialRadial, .gestureBinding]),
            gesture: GestureFacet(isMappable: true, tripletGroupKey: "space.spaceWarpOrigin", surfacesAsScalarGesture: true),
            ui: UIBinding(
                read: { $0.renderSettings?.spaceWarpParam1 ?? 0 },
                write: { cache, v in cache.renderSettings?.spaceWarpParam1 = v },
                persists: false)),

        routedDescriptor(
            ControlCatalog.spaceWarpOriginY,
            placement: .presented(route: .shape(.transformations), section: "Transform Stack", order: 2, presentations: [.fullControls, .radial2D, .spatialRadial, .gestureBinding]),
            gesture: GestureFacet(isMappable: true, tripletGroupKey: "space.spaceWarpOrigin", surfacesAsScalarGesture: true),
            ui: UIBinding(
                read: { $0.renderSettings?.spaceWarpParam2 ?? 0 },
                write: { cache, v in cache.renderSettings?.spaceWarpParam2 = v },
                persists: false)),

        routedDescriptor(
            ControlCatalog.spaceWarpOriginZ,
            placement: .presented(route: .shape(.transformations), section: "Transform Stack", order: 3, presentations: [.fullControls, .radial2D, .spatialRadial, .gestureBinding]),
            gesture: GestureFacet(isMappable: true, tripletGroupKey: "space.spaceWarpOrigin", surfacesAsScalarGesture: true),
            ui: UIBinding(
                read: { $0.renderSettings?.spaceWarpParam3 ?? 0 },
                write: { cache, v in cache.renderSettings?.spaceWarpParam3 = v },
                persists: false))
    ]

    private static func routedDescriptor(
        _ spec: ControlSpec,
        placement: ControlPlacement,
        capability: ParameterCapability = .universal,
        gesture: GestureFacet?,
        ui: UIBinding
    ) -> ParameterDescriptor {
        let runtime = RenderParameterCatalog.byID[spec.id]!
        return ParameterDescriptor(
            spec: spec, placement: placement, requiredPlatformCapabilities: [],
            capability: capability, gesture: gesture, music: runtime.music,
            ui: ui, settings: runtime.settings
        )
    }

    private static let standardPresentations: ControlPresentation = [
        .fullControls, .radial2D, .spatialRadial, .controlFinder
    ]

    /// The key paths own scalar access; only controls with additional edit
    /// semantics supply a commit hook. Nested settings paths retain their
    /// enclosing effect's setter, including normalization and persistence.
    private static func staticDescriptor(
        _ spec: ControlSpec,
        route: AppRoute,
        section: String,
        order: Int,
        requiredPlatformCapabilities: PlatformCapability = [],
        presentations: ControlPresentation? = nil,
        capability: ParameterCapability = .universal,
        ui: @escaping @MainActor @Sendable () -> ReferenceWritableKeyPath<ControlStateStore, Float>,
        settings: ReferenceWritableKeyPath<RenderSettings, Float> & Sendable,
        commit: (@MainActor @Sendable (ControlStateStore) -> Void)? = nil
    ) -> ParameterDescriptor {
        staticDescriptor(
            spec, route: route, section: section, order: order,
            requiredPlatformCapabilities: requiredPlatformCapabilities,
            presentations: presentations, capability: capability,
            uiRead: { $0[keyPath: ui()] },
            uiWrite: { store, value in
                store[keyPath: ui()] = value
                if let commit { commit(store) }
                else { store.push(settings, value: value) }
            },
            settingsRead: { $0[keyPath: settings] },
            settingsWrite: { $0[keyPath: settings] = $1 },
            uiStage: { store, value in store[keyPath: ui()] = value },
            uiCommit: { store in
                if let commit { commit(store) }
                else { store.push(settings, value: store[keyPath: ui()]) }
            }
        )
    }

    private static func staticDescriptor(
        _ spec: ControlSpec,
        route: AppRoute,
        section: String,
        order: Int,
        requiredPlatformCapabilities: PlatformCapability = [],
        presentations: ControlPresentation? = nil,
        capability: ParameterCapability = .universal,
        uiRead: @escaping @MainActor @Sendable (ControlStateStore) -> Float,
        uiWrite: @escaping @MainActor @Sendable (ControlStateStore, Float) -> Void,
        settingsRead: @escaping @Sendable (RenderSettings) -> Float,
        settingsWrite: @escaping @Sendable (RenderSettings, Float) -> Void,
        uiStage: (@MainActor @Sendable (ControlStateStore, Float) -> Void)? = nil,
        uiCommit: (@MainActor @Sendable (ControlStateStore) -> Void)? = nil
    ) -> ParameterDescriptor {
        ParameterDescriptor(
            spec: spec,
            placement: .presented(
                route: route,
                section: section,
                order: order,
                presentations: presentations ?? standardPresentations
            ),
            requiredPlatformCapabilities: requiredPlatformCapabilities,
            capability: capability,
            gesture: nil,
            music: nil,
            ui: UIBinding(read: uiRead, write: uiWrite, persists: true, stage: uiStage, commit: uiCommit),
            settings: SettingsBinding(
                read: settingsRead,
                write: settingsWrite
            )
        )
    }

    /// Static UI scalars that previously had a ControlSpec but were excluded
    /// from the vertically integrated descriptor catalog. They remain outside
    /// automation layer stacks while sharing IDs, placement, bindings, and
    /// presentation metadata with every UI surface.
    static let presentationDescriptors: [ParameterDescriptor] = [
        staticDescriptor(
            ControlCatalog.sphericalInversionRadius,
            route: .shape(.transformations), section: "Spherical Inversion", order: 0,
            ui: { \.display.sphericalInversionRadius }, settings: \.sphericalInversionRadius,
            commit: { $0.commitSphericalInversion() }
        ),
        staticDescriptor(
            ControlCatalog.colorIterations,
            route: .look(.mapping), section: "Color Detail", order: 0,
            capability: .requires { $0.usesFormulaIterations },
            ui: { \.color.colorIterations }, settings: \.colorIterations
        ),
        staticDescriptor(
            ControlCatalog.resolutionScale,
            route: .quality(.tuning), section: "Resolution", order: 0,
            ui: { \.quality.resolutionScale }, settings: \.resolutionScale
        ),
        staticDescriptor(
            ControlCatalog.gradientRepeat,
            route: .look(.mapping), section: "Gradient Mapping", order: 1,
            ui: { \.color.gradientState.gradient.repeatCount }, settings: \.gradientRepeat
        ),
        staticDescriptor(
            ControlCatalog.gradientSmoothing,
            route: .look(.mapping), section: "Gradient Mapping", order: 2,
            ui: { \.color.gradientState.gradient.smoothing }, settings: \.gradientSmoothing
        ),
        staticDescriptor(
            ControlCatalog.handAttractionRadius,
            route: .shape(.hands), section: "Hand Attraction", order: 0,
            requiredPlatformCapabilities: [.handTracking],
            ui: { \.handAttraction.radius }, settings: \.handAttractionRadius
        ),
        staticDescriptor(
            ControlCatalog.handAttractionStrength,
            route: .shape(.hands), section: "Hand Attraction", order: 1,
            requiredPlatformCapabilities: [.handTracking],
            ui: { \.handAttraction.strength }, settings: \.handAttractionStrength
        ),
        staticDescriptor(
            ControlCatalog.handAttractionBallScale,
            route: .shape(.hands), section: "Hand Attraction", order: 2,
            requiredPlatformCapabilities: [.handTracking],
            ui: { \.handAttraction.ballScale }, settings: \.handAttractionBallScale
        ),
        staticDescriptor(
            ControlCatalog.handAttractionSoftness,
            route: .shape(.hands), section: "Hand Attraction", order: 3,
            requiredPlatformCapabilities: [.handTracking],
            ui: { \.handAttraction.softness }, settings: \.handAttractionSoftness
        ),
        staticDescriptor(
            ControlCatalog.handAttractionProjectionDistance,
            route: .shape(.hands), section: "Hand Attraction", order: 4,
            requiredPlatformCapabilities: [.handTracking],
            ui: { \.handAttraction.projectionDistance }, settings: \.handAttractionProjectionDistance
        ),
        staticDescriptor(
            ControlCatalog.handAttractionForearmRadius,
            route: .shape(.hands), section: "Hand Attraction", order: 5,
            requiredPlatformCapabilities: [.handTracking],
            ui: { \.handAttraction.forearmRadius }, settings: \.handAttractionForearmRadius
        ),
        staticDescriptor(
            ControlCatalog.handAttractionPocketSize,
            route: .shape(.hands), section: "Hand Pocket", order: 0,
            requiredPlatformCapabilities: [.handTracking],
            ui: { \.handAttraction.pocketSize }, settings: \.handAttractionPocketSize
        ),
        staticDescriptor(
            ControlCatalog.handAttractionPocketSoftness,
            route: .shape(.hands), section: "Hand Pocket", order: 1,
            requiredPlatformCapabilities: [.handTracking],
            ui: { \.handAttraction.pocketSoftness }, settings: \.handAttractionPocketSoftness
        ),
        staticDescriptor(
            ControlCatalog.handPredictionOffset,
            route: .shape(.hands), section: "Hand Tracking", order: 0,
            requiredPlatformCapabilities: [.handTracking],
            ui: { \.handAttraction.predictionOffsetMs }, settings: \.handPredictionOffsetMs
        ),
        staticDescriptor(
            ControlCatalog.gradientCycleSpeed,
            route: .look(.colorCycling), section: "Lighting & Color", order: 0,
            ui: { \.lighting.gradientCycleEffect.speed }, settings: \.gradientCycleEffect.speed,
            commit: { $0.commitGradientCycleEffect() }
        ),
        staticDescriptor(
            ControlCatalog.hueRotationIntensity,
            route: .look(.colorCycling), section: "Lighting & Color", order: 1,
            ui: { \.lighting.hueRotationEffect.intensity }, settings: \.hueRotationEffect.intensity,
            commit: { $0.commitHueRotationEffect() }
        ),
        staticDescriptor(
            ControlCatalog.fogHueRotationSpeed,
            route: .look(.atmosphere), section: "Atmosphere", order: 3,
            ui: { \.lighting.fogEffect.hueRotateSpeed }, settings: \.fogEffect.hueRotateSpeed,
            commit: { $0.commitFogEffect() }
        ),
        staticDescriptor(
            ControlCatalog.polarRotationSpeed,
            route: .look(.motion), section: "Formula", order: 2,
            capability: .requires { $0.supports(.polarRotation) },
            ui: { \.lighting.polarRotationEffect.speed }, settings: \.polarRotationEffect.speed,
            commit: { $0.push(\.polarRotationEffect, value: $0.lighting.polarRotationEffect) }
        ),
        staticDescriptor(
            ControlCatalog.lightVariationRate,
            route: .look(.colorCycling), section: "Lighting & Color", order: 2,
            ui: { \.lighting.lightVariationRate }, settings: \.lightVariationRate,
            commit: { $0.commitLightVariationRate() }
        ),
        staticDescriptor(
            ControlCatalog.pulseSpeed,
            route: .look(.colorCycling), section: "Pulse", order: 0,
            ui: { \.lighting.pulseEffect.speed }, settings: \.pulseEffect.speed,
            commit: { $0.commitPulseEffect() }
        ),
        staticDescriptor(
            ControlCatalog.pulseAmount,
            route: .look(.colorCycling), section: "Pulse", order: 1,
            ui: { \.lighting.pulseEffect.amount }, settings: \.pulseEffect.amount,
            commit: { $0.commitPulseEffect() }
        ),
        staticDescriptor(
            ControlCatalog.linearRailSpeed,
            route: .look(.motion), section: "Linear Rail", order: 0,
            capability: .requires { $0.supports(.linearRail) },
            ui: { \.lighting.linearRailEffect.speed }, settings: \.linearRailEffect.speed,
            commit: { $0.commitLinearRailEffect() }
        ),
        staticDescriptor(
            ControlCatalog.linearRailAmplitude,
            route: .look(.motion), section: "Linear Rail", order: 1,
            capability: .requires { $0.supports(.linearRail) },
            ui: { \.lighting.linearRailEffect.amplitude }, settings: \.linearRailEffect.amplitude,
            commit: { $0.commitLinearRailEffect() }
        ),
        staticDescriptor(
            ControlCatalog.linearRailMultiplier,
            route: .look(.motion), section: "Linear Rail", order: 2,
            capability: .requires { $0.supports(.linearRail) },
            ui: { \.lighting.linearRailEffect.multiplier }, settings: \.linearRailEffect.multiplier,
            commit: { $0.commitLinearRailEffect() }
        ),
        staticDescriptor(
            ControlCatalog.linearRailOrbitAmount,
            route: .look(.motion), section: "Linear Rail", order: 3,
            capability: .requires { $0.supports(.linearRail) },
            ui: { \.lighting.linearRailEffect.orbitAmount }, settings: \.linearRailEffect.orbitAmount,
            commit: { $0.commitLinearRailEffect() }
        ),
        staticDescriptor(
            ControlCatalog.linearRailOrbitSpeed,
            route: .look(.motion), section: "Linear Rail", order: 4,
            capability: .requires { $0.supports(.linearRail) },
            ui: { \.lighting.linearRailEffect.orbitSpeed }, settings: \.linearRailEffect.orbitSpeed,
            commit: { $0.commitLinearRailEffect() }
        ),
        staticDescriptor(
            ControlCatalog.maxRaySteps,
            route: .quality(.tuning), section: "Render Budget", order: 1,
            uiRead: { Float($0.quality.baseMaxRaySteps) },
            uiWrite: { cache, value in
                let rounded = Int(value.rounded())
                cache.quality.baseMaxRaySteps = rounded
                cache.push(\.baseMaxRaySteps, value: rounded)
            },
            settingsRead: { Float($0.baseMaxRaySteps) },
            settingsWrite: { $0.baseMaxRaySteps = Int($1.rounded()) }
        ),
        // Retired controls have no searchable destination: over-relaxation is
        // internal tuning, foveation requires compute, and Distance Falloff is
        // withheld until specialized geometry and hit caches agree.
        staticDescriptor(
            ControlCatalog.coneMarchStrength,
            route: .quality(.advanced), section: "Advanced", order: 0,
            ui: { \.quality.coneMarchStrength }, settings: \.coneMarchStrength
        ),
        staticDescriptor(
            ControlCatalog.hitDistance,
            route: .quality(.advanced), section: "Advanced", order: 1,
            ui: { \.quality.hitDistance }, settings: \.hitDistance
        ),
        staticDescriptor(
            ControlCatalog.boundSpaceWidth,
            route: .shape(.bounding), section: "Bound to Space", order: 0,
            ui: { \.quality.boundSpaceWidth }, settings: \.boundSpaceWidth
        ),
        staticDescriptor(
            ControlCatalog.boundSpaceDepth,
            route: .shape(.bounding), section: "Bound to Space", order: 1,
            ui: { \.quality.boundSpaceDepth }, settings: \.boundSpaceDepth
        ),
        staticDescriptor(
            ControlCatalog.boundSpaceHeight,
            route: .shape(.bounding), section: "Bound to Space", order: 2,
            ui: { \.quality.boundSpaceHeight }, settings: \.boundSpaceHeight
        ),
        staticDescriptor(
            ControlCatalog.boundAmbientStrength,
            route: .shape(.bounding), section: "Bound to Space", order: 3,
            ui: { \.quality.boundAmbientStrength }, settings: \.boundAmbientStrength
        ),
        staticDescriptor(
            ControlCatalog.boundingShapeRadius,
            route: .shape(.bounding), section: "Shape", order: 0,
            ui: { \.quality.boundingShapeRadius }, settings: \.boundingShapeRadius
        ),
        staticDescriptor(
            ControlCatalog.boundingShapeShadowDepth,
            route: .shape(.bounding), section: "Shape", order: 1,
            ui: { \.quality.boundingShapeShadowDepth }, settings: \.boundingShapeShadowDepth
        ),
        staticDescriptor(
            ControlCatalog.colorSchemeContrast,
            route: .look(.lighting), section: "Color Grade", order: 1,
            ui: { \.color.colorSchemeContrast }, settings: \.colorSchemeContrast
        ),
        staticDescriptor(
            ControlCatalog.colorSchemeVibrance,
            route: .look(.lighting), section: "Color Grade", order: 2,
            ui: { \.color.colorSchemeVibrance }, settings: \.colorSchemeVibrance
        ),
        staticDescriptor(
            ControlCatalog.colorSchemeCurve,
            route: .look(.lighting), section: "Color Grade", order: 3,
            ui: { \.color.colorSchemeCurve }, settings: \.colorSchemeCurve
        ),
        staticDescriptor(
            ControlCatalog.colorSchemeShadows,
            route: .look(.lighting), section: "Color Grade", order: 4,
            ui: { \.color.colorSchemeShadows }, settings: \.colorSchemeShadows
        ),
        staticDescriptor(
            ControlCatalog.colorSchemeHighlights,
            route: .look(.lighting), section: "Color Grade", order: 5,
            ui: { \.color.colorSchemeHighlights }, settings: \.colorSchemeHighlights
        ),
        staticDescriptor(
            ControlCatalog.colorSchemeGamma,
            route: .look(.lighting), section: "Color Grade", order: 6,
            ui: { \.color.colorSchemeGamma }, settings: \.colorSchemeGamma
        ),
        staticDescriptor(
            ControlCatalog.lightingSoftness,
            route: .look(.lighting), section: "Lighting Finish", order: 0,
            ui: { \.color.lightingSoftness }, settings: \.lightingSoftness
        ),
        staticDescriptor(
            ControlCatalog.cellShadingLevels,
            route: .look(.lighting), section: "Lighting Finish", order: 1,
            ui: { \.color.cellShadingLevels }, settings: \.cellShadingLevels
        ),
        staticDescriptor(
            ControlCatalog.aoStrength,
            route: .look(.lighting), section: "Lighting Finish", order: 2,
            ui: { \.color.aoStrength }, settings: \.aoStrength
        ),
        staticDescriptor(
            ControlCatalog.tonemapStrength,
            route: .look(.lighting), section: "Lighting Finish", order: 3,
            ui: { \.color.tonemapStrength }, settings: \.tonemapStrength
        ),
        staticDescriptor(
            ControlCatalog.vignetteStrength,
            route: .look(.lighting), section: "Lighting Finish", order: 4,
            ui: { \.color.vignetteStrength }, settings: \.vignetteStrength
        ),
        staticDescriptor(
            ControlCatalog.colorSchemeAutoInterval,
            route: .look(.colorCycling), section: "Automatic Color", order: 0,
            ui: { \.color.colorSchemeAutoInterval }, settings: \.colorSchemeAutoInterval
        ),
        staticDescriptor(
            ControlCatalog.colorSchemeTransitionDuration,
            route: .look(.colorCycling), section: "Automatic Color", order: 1,
            ui: { \.color.colorSchemeTransitionDuration }, settings: \.colorSchemeTransitionDuration
        ),
        staticDescriptor(
            ControlCatalog.safetyBubbleMixedRadius,
            route: .shape(.space), section: "Safety", order: 1,
            requiredPlatformCapabilities: [.spatialMenu],
            ui: { \.safetyBubble.mixedRadius }, settings: \.safetyBubbleMixedRadius
        ),
        staticDescriptor(
            ControlCatalog.safetyBubbleBlend,
            route: .shape(.space), section: "Safety", order: 2,
            ui: { \.safetyBubble.strength }, settings: \.safetyBubbleBlend
        ),
        staticDescriptor(
            ControlCatalog.platformRadius,
            route: .settings(.display), section: "Platform", order: 0,
            requiredPlatformCapabilities: [.spatialMenu],
            ui: { \.display.platformRadius }, settings: \.platformRadius,
            commit: { $0.commitPlatformRadius() }
        ),
        staticDescriptor(
            ControlCatalog.edgeStrength,
            route: .look(.grading), section: "Edge Detection (Canny-style)", order: 0,
            uiRead: { $0.lighting.edgeDetectionEffect.strength },
            uiWrite: { cache, value in cache.lighting.edgeDetectionEffect.setStrength(value); cache.commitEdgeDetectionEffect() },
            settingsRead: { $0.edgeDetectionEffect.strength },
            settingsWrite: { settings, value in var effect = settings.edgeDetectionEffect; effect.setStrength(value); settings.edgeDetectionEffect = effect }
        ),
        staticDescriptor(
            ControlCatalog.edgeThreshold,
            route: .look(.grading), section: "Edge Detection (Canny-style)", order: 1,
            ui: { \.lighting.edgeDetectionEffect.threshold }, settings: \.edgeDetectionEffect.threshold,
            commit: { $0.commitEdgeDetectionEffect() }
        ),
        staticDescriptor(
            ControlCatalog.edgeSoftness,
            route: .look(.grading), section: "Edge Detection (Canny-style)", order: 2,
            ui: { \.lighting.edgeDetectionEffect.softness }, settings: \.edgeDetectionEffect.softness,
            commit: { $0.commitEdgeDetectionEffect() }
        ),
        staticDescriptor(
            ControlCatalog.edgeWindowRadius,
            route: .look(.grading), section: "Edge Detection (Canny-style)", order: 3,
            uiRead: { Float($0.lighting.edgeDetectionEffect.windowRadius) },
            uiWrite: { cache, value in cache.lighting.edgeDetectionEffect.windowRadius = Int(value.rounded()); cache.commitEdgeDetectionEffect() },
            settingsRead: { Float($0.edgeDetectionEffect.windowRadius) },
            settingsWrite: { settings, value in var effect = settings.edgeDetectionEffect; effect.windowRadius = Int(value.rounded()); settings.edgeDetectionEffect = effect }
        ),
        staticDescriptor(
            ControlCatalog.edgeSampleSpacing,
            route: .look(.grading), section: "Edge Detection (Canny-style)", order: 4,
            ui: { \.lighting.edgeDetectionEffect.sampleSpacing }, settings: \.edgeDetectionEffect.sampleSpacing,
            commit: { $0.commitEdgeDetectionEffect() }
        ),
        staticDescriptor(
            ControlCatalog.edgeSmoothing,
            route: .look(.grading), section: "Edge Detection (Canny-style)", order: 5,
            ui: { \.lighting.edgeDetectionEffect.smoothing }, settings: \.edgeDetectionEffect.smoothing,
            commit: { $0.commitEdgeDetectionEffect() }
        ),
        staticDescriptor(
            ControlCatalog.edgeAntiAliasing,
            route: .look(.grading), section: "Edge Detection (Canny-style)", order: 6,
            ui: { \.lighting.edgeDetectionEffect.antiAliasing }, settings: \.edgeDetectionEffect.antiAliasing,
            commit: { $0.commitEdgeDetectionEffect() }
        ),

    ]

    /// Retained engine settings have metadata but no destination or UI binding.
    /// Keeping them explicit preserves registry completeness without advertising
    /// controls that the user can no longer edit.
    private static func internalDescriptor(
        _ spec: ControlSpec,
        read: @escaping @Sendable (RenderSettings) -> Float,
        write: @escaping @Sendable (RenderSettings, Float) -> Void
    ) -> ParameterDescriptor {
        ParameterDescriptor(
            spec: spec,
            placement: .internalOnly,
            requiredPlatformCapabilities: [],
            capability: .universal,
            gesture: nil,
            music: nil,
            ui: UIBinding(read: { _ in spec.defaultValue }, write: { _, _ in }, persists: false),
            settings: SettingsBinding(
                read: read, write: write
            )
        )
    }

    private static let internalDescriptors: [ParameterDescriptor] = [
        internalDescriptor(ControlCatalog.overRelaxationMax,
                           read: { $0.overRelaxationMax }, write: { $0.overRelaxationMax = $1 }),
        internalDescriptor(ControlCatalog.distanceLODStrength,
                           read: { $0.distanceLODStrength }, write: { $0.distanceLODStrength = $1 })
    ]

    static let allDescriptors: [ParameterDescriptor] = routedDescriptors + presentationDescriptors + internalDescriptors

    static let bakeStableShaderParameters = ToggleDescriptor(
        controlID: ControlID("toggle.quality.bakeStableShaderParameters"),
        name: "Bake Stable Shader Parameters", icon: "cpu",
        placement: .presented(route: .quality(.advanced), section: "Advanced", order: 0,
                              presentations: [.fullControls, .controlFinder]),
        requiredPlatformCapabilities: [],
        read: { $0.quality.bakeStableShaderParameters },
        write: { cache, enabled in
            cache.quality.bakeStableShaderParameters = enabled
            cache.push(\.bakeStableShaderParameters, value: enabled)
        }
    )

    static let toggleDescriptors: [ToggleDescriptor] = [
        bakeStableShaderParameters,
        ToggleDescriptor(
            controlID: ControlID("toggle.quality.marchHeatmap"), name: "Raymarch Heatmap", icon: "flame",
            placement: .presented(route: .quality(.advanced), section: "Advanced", order: 1,
                                  presentations: [.fullControls, .controlFinder]),
            requiredPlatformCapabilities: [],
            // Diagnostic view, not scene state: never saved.
            read: { _ in MarchHeatmapSwitch.shared.enabled },
            write: { _, value in MarchHeatmapSwitch.shared.enabled = value }
        ),
        ToggleDescriptor(
            controlID: ControlID("toggle.effect.glow"), name: "Glow", icon: "sun.max",
            placement: .presented(route: .look(.atmosphere), section: "Lighting & Color", order: 0, presentations: [.fullControls, .quickToggles, .radial2D]),
            requiredPlatformCapabilities: [],
            read: { $0.lighting.glowEffect.enabled },
            write: { cache, value in cache.lighting.glowEffect.enabled = value; cache.commitGlowEffect() }
        ),
        ToggleDescriptor(
            controlID: ControlID("toggle.effect.bloom"), name: "Bloom", icon: "sparkles",
            placement: .presented(route: .look(.atmosphere), section: "Lighting & Color", order: 1, presentations: [.fullControls, .quickToggles, .radial2D]),
            requiredPlatformCapabilities: [],
            read: { $0.lighting.bloomEffect.enabled },
            write: { cache, value in cache.lighting.bloomEffect.enabled = value; cache.commitBloomEffect() }
        ),
        ToggleDescriptor(
            controlID: ControlID("toggle.effect.fog"), name: "Fog", icon: "cloud.fog",
            placement: .presented(route: .look(.atmosphere), section: "Lighting & Color", order: 2, presentations: [.fullControls, .quickToggles, .radial2D]),
            requiredPlatformCapabilities: [],
            read: { $0.lighting.fogEffect.enabled },
            write: { cache, value in cache.lighting.fogEffect.enabled = value; cache.commitFogEffect() }
        ),
        ToggleDescriptor(
            controlID: ControlID("toggle.input.audioReactive"), name: "Audio Reactive", icon: "waveform",
            placement: .presented(route: .input(.reactive), section: "Audio", order: 0, presentations: [.fullControls, .quickToggles, .radial2D, .spatialRadial]),
            requiredPlatformCapabilities: [],
            read: { $0.audioReactive.fractalAudioReactiveEnabled },
            write: { cache, value in
                cache.audioReactive.fractalAudioReactiveEnabled = value
                cache.push(\.fractalAudioReactiveEnabled, value: value)
            }
        ),
        ToggleDescriptor(
            controlID: ControlID("toggle.quality.smartAdvance"), name: "Smart Advance", icon: "bolt",
            placement: .presented(route: .quality(.advanced), section: "Performance", order: 0, presentations: [.fullControls, .quickToggles, .radial2D, .spatialRadial]),
            requiredPlatformCapabilities: [],
            read: { $0.quality.smartAdvanceEnabled },
            write: { cache, value in cache.quality.smartAdvanceEnabled = value; cache.push(\.smartAdvanceEnabled, value: value) }
        ),
        ToggleDescriptor(
            controlID: ControlID("toggle.display.sliderWindowFade"), name: "Fade Window on Slide", icon: "rectangle.dashed",
            placement: .presented(route: .quality(.tuning), section: "Display", order: 0, presentations: [.quickToggles]),
            requiredPlatformCapabilities: [.spatialMenu],
            // Device setting, not scene state.
            read: { _ in VisionSliderFocusSwitch.shared.enabled },
            write: { _, value in VisionSliderFocusSwitch.shared.enabled = value }
        ),
        ToggleDescriptor(
            controlID: ControlID("toggle.display.frameRate"), name: "Frame Rate", icon: "speedometer",
            placement: .presented(route: .quality(.metrics), section: "Display", order: 1, presentations: [.quickToggles]),
            requiredPlatformCapabilities: [.spatialMenu],
            // Device setting, not scene state.
            read: { _ in FrameRateReadoutSwitch.shared.enabled },
            write: { _, value in FrameRateReadoutSwitch.shared.enabled = value }
        ),
        ToggleDescriptor(
            controlID: ControlID("toggle.quality.coneMarching"), name: "Cone Marching", icon: "triangle",
            placement: .presented(route: .quality(.advanced), section: "Performance", order: 1, presentations: [.quickToggles, .radial2D, .spatialRadial]),
            requiredPlatformCapabilities: [],
            // Global switch, not scene state: applies to every scene.
            read: { _ in ConeMarchingSwitch.shared.enabled },
            write: { _, value in ConeMarchingSwitch.shared.enabled = value }
        ),
        ToggleDescriptor(
            controlID: ControlID("toggle.quality.selfShadows"), name: "Self-Shadows", icon: "moon",
            placement: .presented(route: .quality(.advanced), section: "Performance", order: 2, presentations: [.fullControls, .quickToggles, .radial2D, .spatialRadial]),
            requiredPlatformCapabilities: [],
            read: { $0.quality.shadowsEnabled },
            write: { cache, value in cache.quality.shadowsEnabled = value; cache.push(\.shadowsEnabled, value: value) }
        ),
        ToggleDescriptor(
            controlID: ControlID("toggle.formula.polarRotation"), name: "Polar Rotation", icon: AppIcons.arrowTriangleheadCounterclockwiseRotate90,
            placement: .presented(route: .look(.motion), section: "Formula", order: 0, presentations: [.fullControls, .quickToggles, .radial2D]),
            requiredPlatformCapabilities: [],
            isAvailable: { $0.fractalType.supports(.polarRotation) },
            read: { $0.lighting.polarRotationEffect.enabled },
            write: { cache, value in cache.lighting.polarRotationEffect.enabled = value; cache.push(\.polarRotationEffect, value: cache.lighting.polarRotationEffect) }
        ),
        ToggleDescriptor(
            controlID: ControlID("toggle.formula.juliaDrift"), name: "Julia Drift", icon: "wind",
            placement: .presented(route: .look(.motion), section: "Formula", order: 1, presentations: [.fullControls, .quickToggles, .radial2D]),
            requiredPlatformCapabilities: [],
            isAvailable: { $0.fractalType.supports(.juliaDrift) },
            read: { $0.lighting.juliaDriftEffect.enabled },
            write: { cache, value in cache.lighting.juliaDriftEffect.enabled = value; cache.commitJuliaDriftEffect() }
        ),
        ToggleDescriptor(
            controlID: ControlID("toggle.effect.hueRotation"), name: "Hue Rotation", icon: "paintpalette",
            placement: .presented(route: .look(.colorCycling), section: "Lighting & Color", order: 3, presentations: [.fullControls, .quickToggles, .radial2D]),
            requiredPlatformCapabilities: [],
            read: { $0.lighting.hueRotationEffect.enabled },
            write: { cache, value in cache.lighting.hueRotationEffect.enabled = value; cache.commitHueRotationEffect() }
        ),
        ToggleDescriptor(
            controlID: ControlID("toggle.effect.pulse"), name: "Pulse", icon: "waveform.path.ecg",
            placement: .presented(route: .look(.colorCycling), section: "Lighting & Color", order: 4, presentations: [.fullControls, .quickToggles, .radial2D]),
            requiredPlatformCapabilities: [],
            read: { $0.lighting.pulseEffect.enabled },
            write: { cache, value in cache.lighting.pulseEffect.enabled = value; cache.commitPulseEffect() }
        ),
        ToggleDescriptor(
            controlID: ControlID("toggle.effect.gradientCycle"), name: "Gradient Cycle", icon: "circle.hexagongrid",
            placement: .presented(route: .look(.colorCycling), section: "Lighting & Color", order: 5, presentations: [.fullControls, .quickToggles, .radial2D]),
            requiredPlatformCapabilities: [],
            read: { $0.lighting.gradientCycleEffect.enabled },
            write: { cache, value in cache.lighting.gradientCycleEffect.enabled = value; cache.commitGradientCycleEffect() }
        ),
        ToggleDescriptor(
            controlID: ControlID("toggle.motion.orbit"), name: "Motion Orbiting", icon: "circle.dotted",
            placement: .presented(route: .look(.motion), section: "Motion", order: 0, presentations: [.fullControls, .quickToggles, .radial2D]),
            requiredPlatformCapabilities: [],
            read: { $0.orbitEnabled },
            write: { cache, value in cache.setOrbitEnabled(value) }
        ),
        ToggleDescriptor(
            controlID: ControlID("toggle.effect.linearRail"), name: "Linear Rail", icon: "slider.horizontal.below.rectangle",
            placement: .presented(route: .look(.motion), section: "Motion", order: 1, presentations: [.fullControls, .quickToggles, .radial2D]),
            requiredPlatformCapabilities: [],
            isAvailable: { $0.fractalType.supports(.linearRail) },
            read: { $0.lighting.linearRailEffect.enabled },
            write: { cache, value in cache.lighting.linearRailEffect.enabled = value; cache.commitLinearRailEffect() }
        ),
        ToggleDescriptor(
            controlID: ControlID("toggle.space.sphereProjection"), name: "Sphere Projection", icon: "globe.asia.australia",
            placement: .presented(route: .shape(.transformations), section: "Space", order: 0, presentations: [.fullControls, .quickToggles, .radial2D]),
            requiredPlatformCapabilities: [],
            isAvailable: { $0.fractalType.supports(.sphereProjection) },
            read: { $0.display.sphereProjectionEnabled },
            write: { cache, value in cache.display.sphereProjectionEnabled = value; cache.commitSphereProjection() }
        ),
        ToggleDescriptor(
            controlID: ControlID("toggle.space.boundToSpace"), name: "Bound to Space", icon: "house",
            placement: .presented(route: .shape(.bounding), section: "Space", order: 1, presentations: [.fullControls, .quickToggles, .radial2D]),
            requiredPlatformCapabilities: [],
            read: { $0.quality.boundToSpaceEnabled },
            write: { $0.setBoundToSpaceEnabled($1) }
        ),
        ToggleDescriptor(
            controlID: ControlID("toggle.space.boundingShape"), name: "Bounding Shape", icon: "circle.dashed",
            placement: .presented(route: .shape(.bounding), section: "Space", order: 2, presentations: [.fullControls, .quickToggles, .radial2D, .spatialRadial]),
            requiredPlatformCapabilities: [],
            read: { $0.quality.boundingSphereSkipEnabled },
            write: { $0.setBoundingShapeEnabled($1) }
        ),
        ToggleDescriptor(
            controlID: ControlID("toggle.effect.beatFlash"), name: "Beat Flash", icon: "bolt",
            placement: .presented(route: .look(.motion), section: "Audio", order: 1, presentations: [.fullControls, .quickToggles, .radial2D]),
            requiredPlatformCapabilities: [],
            read: { $0.lighting.beatFlashEffect.enabled },
            write: { cache, value in cache.lighting.beatFlashEffect.enabled = value; cache.commitBeatFlashEffect() }
        ),
        ToggleDescriptor(
            controlID: ControlID("toggle.audio.bass"), name: "Bass", icon: "speaker.wave.1",
            placement: .presented(route: .input(.reactive), section: "Audio", order: 2, presentations: [.quickToggles]),
            requiredPlatformCapabilities: [],
            isAvailable: { $0.audioReactive.fractalAudioReactiveEnabled },
            read: { $0.audioReactive.bassSensitivity > 0 },
            write: { cache, value in cache.audioReactive.bassSensitivity = value ? 1 : 0; cache.push(\.bassSensitivity, value: value ? 1 : 0) }
        ),
        ToggleDescriptor(
            controlID: ControlID("toggle.audio.mid"), name: "Mid", icon: "speaker.wave.2",
            placement: .presented(route: .input(.reactive), section: "Audio", order: 3, presentations: [.quickToggles]),
            requiredPlatformCapabilities: [],
            isAvailable: { $0.audioReactive.fractalAudioReactiveEnabled },
            read: { $0.audioReactive.midSensitivity > 0 },
            write: { cache, value in cache.audioReactive.midSensitivity = value ? 1 : 0; cache.push(\.midSensitivity, value: value ? 1 : 0) }
        ),
        ToggleDescriptor(
            controlID: ControlID("toggle.audio.treble"), name: "Treble", icon: "speaker.wave.3",
            placement: .presented(route: .input(.reactive), section: "Audio", order: 4, presentations: [.quickToggles]),
            requiredPlatformCapabilities: [],
            isAvailable: { $0.audioReactive.fractalAudioReactiveEnabled },
            read: { $0.audioReactive.trebleSensitivity > 0 },
            write: { cache, value in cache.audioReactive.trebleSensitivity = value ? 1 : 0; cache.push(\.trebleSensitivity, value: value ? 1 : 0) }
        ),
        ToggleDescriptor(
            controlID: ControlID("toggle.audio.beat"), name: "Beat", icon: "metronome",
            placement: .presented(route: .input(.reactive), section: "Audio", order: 5, presentations: [.quickToggles]),
            requiredPlatformCapabilities: [],
            isAvailable: { $0.audioReactive.fractalAudioReactiveEnabled },
            read: { $0.audioReactive.beatSensitivity > 0 },
            write: { cache, value in cache.audioReactive.beatSensitivity = value ? 1 : 0; cache.push(\.beatSensitivity, value: value ? 1 : 0) }
        ),
        ToggleDescriptor(
            controlID: ControlID("toggle.quality.zoomFog"), name: "Zoom Fog Comp", icon: "cloud.fog",
            placement: .presented(route: .shape(.space), section: "Viewport", order: 2, presentations: [.fullControls, .quickToggles, .radial2D]),
            requiredPlatformCapabilities: [],
            isAvailable: { _ in PlatformProfile.current.platform != .visionOS },
            read: { $0.quality.zoomFogCompensationEnabled },
            write: { cache, value in cache.quality.zoomFogCompensationEnabled = value; cache.push(\.zoomFogCompensationEnabled, value: value) }
        )
    ]

    static let actionDescriptors: [ActionDescriptor] = [
        ActionDescriptor(
            controlID: ControlID("action.viewport.reset"), name: "Reset View", icon: "arrow.counterclockwise",
            placement: .presented(route: .shape(.space), section: "Viewport", order: 0, presentations: [.fullControls, .radial2D, .spatialRadial]),
            requiredPlatformCapabilities: [], command: .resetViewport
        ),
        ActionDescriptor(
            controlID: ControlID("action.viewport.center"), name: "Centre View", icon: "scope",
            placement: .presented(route: .shape(.space), section: "Viewport", order: 1, presentations: [.fullControls, .radial2D, .spatialRadial]),
            requiredPlatformCapabilities: [], command: .centerViewport
        ),
        ActionDescriptor(
            controlID: ControlID("action.animation.editor"), name: "Animation Editor", icon: AppIcons.pencilAndListClipboard,
            placement: .presented(route: .animationLibrary, section: "Animation", order: 0, presentations: [.fullControls, .radial2D, .spatialRadial, .controlFinder]),
            requiredPlatformCapabilities: [], command: .openAnimationEditor
        )
    ]

    static let semanticDescriptors: [SemanticControlDescriptor] =
        allDescriptors.map(SemanticControlDescriptor.scalar)
        + toggleDescriptors.map(SemanticControlDescriptor.toggle)
        + actionDescriptors.map(SemanticControlDescriptor.action)

    /// Content-derived revision for projection cache keys. Replaces the
    /// hardcoded `catalogRevision: 1` at the presentation edges, which would
    /// have silently served stale cached projections after any future
    /// catalog edit. (Per-process consistent — projection caches are
    /// in-process.) Recomputed only if the catalog content changes in a
    /// future build, because this is a `static let`.
    static let catalogRevision: Int = {
        var hasher = Hasher()
        for descriptor in semanticDescriptors {
            hasher.combine(descriptor.id.rawValue)
            hasher.combine(String(describing: descriptor.placement))
            hasher.combine(descriptor.requiredPlatformCapabilities.rawValue)
        }
        return hasher.finalize()
    }()

    static let semanticByID: [ControlID: SemanticControlDescriptor] =
        Dictionary(uniqueKeysWithValues: semanticDescriptors.map { ($0.id, $0) })

    /// Routed descriptors keyed by id.
    static let byID: [String: ParameterDescriptor] =
        Dictionary(uniqueKeysWithValues: routedDescriptors.map { ($0.id, $0) })

    static let allByID: [String: ParameterDescriptor] =
        Dictionary(uniqueKeysWithValues: allDescriptors.map { ($0.id, $0) })

    /// Narrowed off-main projection: the dispatch path looks up ONLY the `@Sendable`
    /// settings pair, never the full descriptor (which carries the @MainActor ui pair).
    static func settingsBinding(for id: String) -> SettingsBinding? { RenderParameterCatalog.byID[id]?.settings }
}
