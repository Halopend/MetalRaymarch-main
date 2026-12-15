import Testing

@testable import Threshold

@MainActor
@Suite("Control catalog convergence")
struct ControlCatalogConvergenceTests {
    @Test("Motion quick toggles update authoritative renderer settings")
    func motionQuickToggles() throws {
        let settings = RenderSettings()
        let store = ControlStateStore(renderSettings: settings)
        let access = ControlAccessService(store: store)
        for rawID in ["toggle.motion.orbit", "toggle.effect.linearRail"] {
            let id = ControlID(rawID)
            let descriptor = try #require(ParameterCatalog.toggleDescriptors.first { $0.controlID == id })
            #expect(descriptor.placement.presentations.contains(.quickToggles))
            access.writeToggle(true, to: id)
            #expect(access.readToggle(id) == true)
            if rawID == "toggle.motion.orbit" {
                #expect(settings.orbitEnabled)
            } else {
                #expect(settings.linearRailEffect.enabled)
            }
            access.writeToggle(false, to: id)
            #expect(access.readToggle(id) == false)
        }
        settings.orbitEnabled = true
        store.loadFromSettings()
        #expect(store.orbitEnabled)
    }

    @Test("Live writes are presentation-independent")
    func presentationWriteParity() {
        let settings = RenderSettings()
        let store = ControlStateStore(renderSettings: settings)
        let access = ControlAccessService(store: store)
        let id = ControlCatalog.fractalScale.controlID

        // Flat, radial, and spatial presenters all resolve this same semantic ID
        // through ControlAccessService. Replaying their writes must hit one value.
        for value: Float in [-2.5, 3.25, 7.5] {
            access.write(value, to: id)
            #expect(access.read(id) == value)
            #expect(settings.targetFractalScale == value)
        }
    }

    @Test("Every static scalar resolves through the shared presentation edge")
    func everyStaticScalarResolves() {
        let settings = RenderSettings()
        let store = ControlStateStore(renderSettings: settings)
        let access = ControlAccessService(store: store)

        for descriptor in ParameterCatalog.allDescriptors {
            access.write(descriptor.spec.defaultValue, to: descriptor.controlID)
            let value = access.read(descriptor.controlID)
            #expect(value != nil, "Missing live resolver for \(descriptor.id)")
            if let value {
                #expect(
                    abs(value - descriptor.spec.defaultValue) < 0.0001,
                    "\(descriptor.id) wrote \(descriptor.spec.defaultValue) but read \(value)"
                )
            }
        }
    }

    @Test("Only iterative bases expose iteration controls in radial menus")
    func iterationControlAvailability() {
        let cache = ControlCatalogProjectionCache()
        for type in FractalModelType.allCases {
            for presentation in [ControlPresentation.radial2D, .spatialRadial] {
                let sections = cache.sections(for: ControlCatalogProjectionKey(
                    profile: presentation == .radial2D ? .macOS : .visionOS,
                    route: nil, presentation: presentation, fractalType: type,
                    catalogRevision: ParameterCatalog.catalogRevision, transformRevision: 0, featureFlags: 0
                ))
                let ids = Set(sections.flatMap(\.controlIDs))
                let iterative = type != .constructionPrimitive
                #expect(ids.contains(ControlCatalog.iterations.controlID) == iterative)
                #expect(ids.contains(ControlCatalog.colorIterations.controlID) == iterative)
                #expect(ids.contains(ControlCatalog.maxRaySteps.controlID))
            }
        }
    }

    @Test("Switching to a folded sphere blocks stale iteration edits and preserves the budgets")
    func primitiveIterationEdits() throws {
        let settings = RenderSettings()
        let store = ControlStateStore(renderSettings: settings)
        let access = ControlAccessService(store: store)
        func slider(_ spec: ControlSpec) throws -> RadialSliderBinding {
            let descriptor = try #require(ParameterCatalog.allByID[spec.id])
            return RadialMenuProjectionFactory.sliderBinding(for: descriptor, access: access)
        }
        settings.fractalType = .mandelbox
        store.loadFromSettings()
        let iterations = try slider(ControlCatalog.iterations)
        let color = try slider(ControlCatalog.colorIterations)
        let raySteps = try slider(ControlCatalog.maxRaySteps)
        iterations.writeIfEnabled(12)
        color.writeIfEnabled(7)

        settings.fractalType = .constructionPrimitive
        settings.formulaParams = FractalPrimitiveKind.sphere.bundledFormulaParams
        settings.spaceWarpStack = warpGroup([
            warpOp(.boxFold), warpOp(.sphereFold), warpOp(.scale, strength: -1.5)
        ], iterations: 10, mode: .mandelboxRecurrence)
        store.loadFromSettings()
        #expect(!iterations.isEnabled())
        #expect(!color.isEnabled())
        iterations.writeIfEnabled(4)
        color.writeIfEnabled(3)
        let mediumSteps = QualityPreset.medium.raySteps
        raySteps.writeIfEnabled(Float(mediumSteps))
        #expect(iterations.read() == 12)
        #expect(color.read() == 7)
        #expect(settings.baseFractalIterations == 12)
        #expect(settings.colorIterations == 7)
        #expect(settings.baseMaxRaySteps == mediumSteps)
        #expect(settings.spaceWarpStack.first?.groupIterations == 10)
        #expect(QualityPreset.detect(fractalIterations: 12, raySteps: mediumSteps, fractalType: .constructionPrimitive) == .medium)
        #expect(QualityPreset.detect(fractalIterations: 12, raySteps: mediumSteps, fractalType: .mandelbox) == nil)

        settings.fractalType = .octahedron
        store.loadFromSettings()
        iterations.writeIfEnabled(9)
        color.writeIfEnabled(6)
        #expect(settings.baseFractalIterations == 9)
        #expect(settings.colorIterations == 6)
    }

    @Test("Projection cache keys exclude live slider values")
    func projectionDoesNotRebuildForLiveValues() {
        let settings = RenderSettings()
        let store = ControlStateStore(renderSettings: settings)
        let access = ControlAccessService(store: store)
        let cache = ControlCatalogProjectionCache()
        let key = ControlCatalogProjectionKey(
            profile: .macOS,
            route: .input(.parameters),
            presentation: .radial2D,
            fractalType: .mandelbox,
            catalogRevision: 1,
            transformRevision: 1,
            featureFlags: 0
        )

        let before = cache.sections(for: key)
        access.write(6.25, to: ControlCatalog.fractalScale.controlID)
        let after = cache.sections(for: key)
        #expect(after == before)
        #expect(after.flatMap(\.controlIDs).contains(ControlCatalog.fractalScale.controlID))
    }

    @Test("Platform profiles expose only their native input capabilities")
    func platformCapabilityMatrix() {
        #expect(PlatformProfile.macOS.supports([.pointerViewport, .twoDimensionalRadial]))
        #expect(!PlatformProfile.macOS.supports(.touchViewport))
        #expect(PlatformProfile.iPadOS.supports([.touchViewport, .tiltInput, .hardwareKeyboard]))
        #expect(!PlatformProfile.iPadOS.supports(.handTracking))
        #expect(PlatformProfile.visionOS.supports([.handTracking, .spatialMenu, .gestureEditing]))
        #expect(!PlatformProfile.visionOS.supports(.twoDimensionalRadial))
    }

    @Test("Spatial quick controls are a catalog projection")
    func spatialQuickControlProjection() {
        let ids = Set(ParameterCatalog.toggleDescriptors.compactMap { descriptor -> ControlID? in
            guard PlatformProfile.visionOS.supports(descriptor.requiredPlatformCapabilities),
                  descriptor.placement.presentations.contains(.spatialRadial) else { return nil }
            return descriptor.controlID
        })
        #expect(ids == [
            ControlID("toggle.space.boundingShape"),
            ControlID("toggle.quality.selfShadows"),
            ControlID("toggle.quality.smartAdvance"),
            ControlID("toggle.quality.coneMarching"),
            ControlID("toggle.input.audioReactive"),
        ])
    }

    @Test("Hand controls are filtered solely by the injected capability profile")
    func handControlCapabilityFiltering() {
        let cache = ControlCatalogProjectionCache()
        func ids(for profile: PlatformProfile) -> Set<ControlID> {
            Set(cache.sections(for: ControlCatalogProjectionKey(
                profile: profile,
                route: .shape(.hands),
                presentation: .fullControls,
                fractalType: .mandelbox,
                catalogRevision: 1,
                transformRevision: 0,
                featureFlags: 0
            )).flatMap(\.controlIDs))
        }

        #expect(ids(for: .macOS).isEmpty)
        #expect(ids(for: .iPadOS).isEmpty)
        #expect(ids(for: .visionOS) == [
            ControlCatalog.handAttractionRadius.controlID,
            ControlCatalog.handAttractionStrength.controlID,
            ControlCatalog.handAttractionBallScale.controlID,
            ControlCatalog.handAttractionSoftness.controlID,
            ControlCatalog.handAttractionProjectionDistance.controlID,
            ControlCatalog.handAttractionForearmRadius.controlID,
            ControlCatalog.handAttractionPocketSize.controlID,
            ControlCatalog.handAttractionPocketSoftness.controlID,
            ControlCatalog.handPredictionOffset.controlID,
        ])
    }
}
