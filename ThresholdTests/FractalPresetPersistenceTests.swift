//
//  FractalPresetPersistenceTests.swift
//  ThresholdTests
//
//  Guards the second lossy-persistence fix: visual scene-state fields that
//  lived in the domain configs (Display/Color/Lighting/SafetyBubble) but were
//  never captured by FractalPreset, so authoring them then saving silently lost
//  them on reload — the same class of bug as the sphere transforms in
//  SpaceModuleTests. Device-local performance/acceleration settings
//  (QualityConfig) are deliberately NOT persisted, with one deliberate
//  exception: the Bound-to-Space room clip — its enable+mode are scene-authored
//  art (round-trip tested below). The manual room dims ride along for now, but
//  intent (2026-07-04) is auto-sizing from the sensed room, manual dims a
//  Mac/dev fallback — see REBUILD_ARCHITECTURE.md §4.5.
//

import Testing
import Foundation
import simd
@testable import Threshold

@Suite("FractalPreset — previously-dropped scene state round-trips")
struct FractalPresetPersistenceTests {
    @Test func legacyEdgeSamplingDefaults() throws {
        let data = Data(#"{"enabled":true,"strength":0.8,"threshold":0.1,"softness":0.06,"windowRadius":1}"#.utf8)
        let effect = try JSONDecoder().decode(EdgeDetectionEffect.self, from: data)
        #expect(effect == .outline)
    }


    @Test("User scene tags survive Codable and remain backward-compatible")
    func tagsRoundTrip() throws {
        var preset = FractalPreset(name: "Tagged")
        preset.tags = ["Favorites", "cavern"]

        let data = try JSONEncoder().encode(preset)
        let decoded = try JSONDecoder().decode(FractalPreset.self, from: data)
        #expect(decoded.tags == ["Favorites", "cavern"])

        var legacyObject = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        legacyObject.removeValue(forKey: "tags")
        let legacyData = try JSONSerialization.data(withJSONObject: legacyObject)
        let legacyDecoded = try JSONDecoder().decode(FractalPreset.self, from: legacyData)
        #expect(legacyDecoded.tags.isEmpty)
    }

    @Test("platformVisibility is canonical; legacy reserved tags decode into it")
    func platformVisibilityIsCanonical() throws {
        // A file written by an older build: reserved tag in `tags`, no field.
        var legacy = FractalPreset(name: "Legacy Screen Only")
        legacy.tags = [SceneTagging.screenOnlyTag, "Favorites"]
        let legacyDecoded = try JSONDecoder().decode(
            FractalPreset.self,
            from: try JSONEncoder().encode(legacy)
        )
        #expect(legacyDecoded.platformVisibility == .flat)
        #expect(legacyDecoded.tags == ["Favorites"], "reserved tags must not surface as user tags")

        // The field round-trips, and the reserved tag is still written for
        // one-release backward compatibility.
        var preset = FractalPreset(name: "Screen Only Thing")
        preset.platformVisibility = .flat
        let data = try JSONEncoder().encode(preset)
        let decoded = try JSONDecoder().decode(FractalPreset.self, from: data)
        #expect(decoded.platformVisibility == .flat)
        #expect(decoded.tags.isEmpty)
        let raw = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect((raw["tags"] as? [String])?.contains(SceneTagging.screenOnlyTag) == true)
        #expect(raw["platformVisibility"] as? String == "flat")

        // Mac-only files from older builds, by field or by tag alone, read as
        // screen-only.
        var macFile = raw
        macFile["platformVisibility"] = "mac"
        macFile["tags"] = [SceneTagging.macOnlyTag]
        #expect(try decodeObject(macFile).platformVisibility == .flat)
        macFile.removeValue(forKey: "platformVisibility")
        #expect(try decodeObject(macFile).platformVisibility == .flat)
        #expect(try decodeObject(macFile).tags.isEmpty)

        // Reserved tags are still recognised in raw tag lists (the decode shim
        // reads them), but there is no tag-writing path any more.
        #expect(SceneTagging.isReserved(SceneTagging.macOnlyTag))
        #expect(SceneTagging.isReserved("mac ONLY"))
        #expect(SceneTagging.isReserved(SceneTagging.screenOnlyTag))
        #expect(!SceneTagging.isReserved("Favorites"))
        #expect(SceneTagging.screenOnlyTag == PlatformVisibility.flatLegacyTag)
        #expect(SceneTagging.macOnlyTag == PlatformVisibility.macLegacyTag)
    }

    private func decodeObject(_ object: [String: Any]) throws -> FractalPreset {
        try JSONDecoder().decode(FractalPreset.self, from: JSONSerialization.data(withJSONObject: object))
    }

    @Test("Jumping Off classification follows the content trait, not a name list")
    func jumpingOffTraitDrivesClassification() throws {
        // A music-reactive scene is not a static starting point by default.
        var reactive = FractalPreset(name: "A space ring Odyssey")
        reactive.musicReactiveMappings = [
            MusicReactiveMapping(target: .glow, source: .bass, amount: 1, isEnabled: true)
        ]
        #expect(!reactive.isJumpingOffPreset)

        // The trait opts it back in — this replaces the old hardcoded name list,
        // so renaming the scene no longer changes its classification.
        reactive.jumpingOff = true
        reactive.name = "Completely Different Name"
        #expect(reactive.isJumpingOffPreset)

        // It round-trips, and an unflagged scene stays "classify by content".
        let decoded = try JSONDecoder().decode(
            FractalPreset.self, from: try JSONEncoder().encode(reactive)
        )
        #expect(decoded.jumpingOff == true)

        let plain = try JSONDecoder().decode(
            FractalPreset.self, from: try JSONEncoder().encode(FractalPreset(name: "Plain"))
        )
        #expect(plain.jumpingOff == nil)
        #expect(plain.isJumpingOffPreset, "a scene with no music mappings is a starting point")
    }

    @Test("Platform / cell-shading / light-rate / extra effects / bubble-fade survive fromSettings → encode → decode → apply")
    func droppedFieldsRoundTrip() throws {
        let settings = RenderSettings()
        settings.fractalType = .mandelbox

        // Display
        settings.platformEnabled = false        // default true
        settings.platformRadius = 1.2           // default 1.888

        // Color
        settings.cellShadingEnabled = true       // default false
        settings.cellShadingLevels = 6.0         // default 4.0
        settings.vignetteStrength = 0.42          // default 1.0

        // Lighting
        settings.lightVariationRate = 0.25       // default 0.5
        var beat = BeatFlashEffect(); beat.enabled = true; beat.intensity = 0.7
        settings.beatFlashEffect = beat
        var polar = PolarRotationEffect(); polar.direction = .clockwise; polar.speed = 0.4
        settings.polarRotationEffect = polar
        var julia = JuliaDriftEffect(); julia.enabled = true; julia.speed = 0.35
        settings.juliaDriftEffect = julia
        var edge = EdgeDetectionEffect.outline
        edge.strength = 0.73
        edge.threshold = 0.09
        edge.softness = 0.04
        edge.windowRadius = 3
        edge.sampleSpacing = 1.25
        edge.smoothing = 0.75
        edge.antiAliasing = 0.65
        settings.edgeDetectionEffect = edge

        // Safety bubble edge fade — get-only on RenderSettings, set via the config.
        // Bubble must be ON: apply() only restores bubble fields for scenes that
        // use the bubble (scenes can enable it, never disable — user-owned).
        var sb = settings.safetyBubbleConfig
        sb.enabled = true
        sb.fadeEnabled = false                    // default true
        sb.fadeWidth = 0.4                        // default 0.1
        settings.safetyBubbleConfig = sb

        // Capture → encode → decode (the path that was silently dropping values).
        let preset = FractalPreset.fromSettings(settings, name: "Dropped")
        #expect(preset.platformEnabled == false)
        #expect(preset.cellShadingEnabled == true)
        #expect(abs((preset.sceneState?.color.vignetteStrength ?? -1) - 0.42) < 1e-5)
        #expect(preset.edgeDetectionEffect?.enabled == true)
        #expect(preset.safetyBubbleFadeEnabled == false)

        let data = try JSONEncoder().encode(preset)
        let decoded = try JSONDecoder().decode(FractalPreset.self, from: data)

        #expect(decoded.platformEnabled == false)
        #expect(abs((decoded.platformRadius ?? -1) - 1.2) < 1e-5)
        #expect(decoded.cellShadingEnabled == true)
        #expect(abs((decoded.cellShadingLevels ?? -1) - 6.0) < 1e-5)
        #expect(abs((decoded.sceneState?.color.vignetteStrength ?? -1) - 0.42) < 1e-5)
        #expect(abs((decoded.lightVariationRate ?? -1) - 0.25) < 1e-5)
        #expect(decoded.beatFlashEffect?.enabled == true)
        #expect(abs((decoded.beatFlashEffect?.intensity ?? -1) - 0.7) < 1e-5)
        #expect(decoded.polarRotationEffect?.direction == .clockwise)
        #expect(abs((decoded.polarRotationEffect?.speed ?? -1) - 0.4) < 1e-5)
        #expect(decoded.juliaDriftEffect?.enabled == true)
        #expect(abs((decoded.juliaDriftEffect?.speed ?? -1) - 0.35) < 1e-5)
        #expect(decoded.edgeDetectionEffect?.enabled == true)
        #expect(abs((decoded.edgeDetectionEffect?.strength ?? -1) - 0.73) < 1e-5)
        #expect(abs((decoded.edgeDetectionEffect?.threshold ?? -1) - 0.09) < 1e-5)
        #expect(abs((decoded.edgeDetectionEffect?.softness ?? -1) - 0.04) < 1e-5)
        #expect(decoded.edgeDetectionEffect?.windowRadius == 3)
        #expect(decoded.safetyBubbleFadeEnabled == false)
        #expect(abs((decoded.safetyBubbleFadeWidth ?? -1) - 0.4) < 1e-5)

        // Restore into a fresh settings object.
        let fresh = RenderSettings()
        fresh.fractalType = .mandelbox
        decoded.apply(to: fresh)

        #expect(fresh.platformEnabled == false)
        #expect(abs(fresh.platformRadius - 1.2) < 1e-5)
        #expect(fresh.cellShadingEnabled == true)
        #expect(abs(fresh.cellShadingLevels - 6.0) < 1e-5)
        #expect(abs(fresh.vignetteStrength - 0.42) < 1e-5)
        #expect(abs(fresh.lightVariationRate - 0.25) < 1e-5)
        #expect(fresh.beatFlashEffect.enabled == true)
        #expect(abs(fresh.beatFlashEffect.intensity - 0.7) < 1e-5)
        #expect(fresh.polarRotationEffect.direction == .clockwise)
        #expect(abs(fresh.polarRotationEffect.speed - 0.4) < 1e-5)
        #expect(fresh.juliaDriftEffect.enabled == true)
        #expect(abs(fresh.juliaDriftEffect.speed - 0.35) < 1e-5)
        #expect(fresh.edgeDetectionEffect.enabled == true)
        #expect(abs(fresh.edgeDetectionEffect.strength - 0.73) < 1e-5)
        #expect(abs(fresh.edgeDetectionEffect.threshold - 0.09) < 1e-5)
        #expect(abs(fresh.edgeDetectionEffect.softness - 0.04) < 1e-5)
        #expect(fresh.edgeDetectionEffect.windowRadius == 3)
        #expect(fresh.edgeDetectionEffect.sampleSpacing == 1.25)
        #expect(fresh.edgeDetectionEffect.smoothing == 0.75)
        #expect(fresh.edgeDetectionEffect.antiAliasing == 0.65)
        #expect(fresh.safetyBubbleFadeEnabled == false)
        #expect(abs(fresh.safetyBubbleFadeWidth - 0.4) < 1e-5)
    }

    @Test("Edge strength is authoritative, clamps dependent values, and zero bypasses GPU work")
    func edgeStrengthZeroIsOff() {
        let settings = RenderSettings()

        var edge = EdgeDetectionEffect.outline
        edge.strength = -3
        edge.threshold = 9
        edge.softness = -2
        edge.windowRadius = 99
        settings.edgeDetectionEffect = edge

        let normalizedOff = settings.edgeDetectionEffect
        #expect(normalizedOff.enabled == false)
        #expect(normalizedOff.strength == 0)
        // Every edge control is hard-limited: values stay inside the
        // built-in range, however far outside it they were typed or saved.
        #expect(normalizedOff.threshold == ControlCatalog.edgeThreshold.range.upperBound)
        #expect(normalizedOff.softness == ControlCatalog.edgeSoftness.range.lowerBound)
        #expect(normalizedOff.windowRadius == Int(ControlCatalog.edgeWindowRadius.range.upperBound))
        #expect(settings.snapshot().colorSchemeParams.edgeDetectionEnabled == 0)

        let ceiling = Float(ParameterRangeOverrides.extendedMagnitude)
        edge.threshold = -2 * ceiling
        edge.softness = 2 * ceiling
        settings.edgeDetectionEffect = edge
        #expect(settings.edgeDetectionEffect.threshold == ControlCatalog.edgeThreshold.range.lowerBound)
        #expect(settings.edgeDetectionEffect.softness == ControlCatalog.edgeSoftness.range.upperBound)

        edge = normalizedOff
        edge.setStrength(0.6)
        settings.edgeDetectionEffect = edge
        #expect(settings.edgeDetectionEffect.isActive)
        #expect(abs(settings.edgeDetectionEffect.strength - 0.6) < 1e-5)
        #expect(settings.snapshot().colorSchemeParams.edgeDetectionEnabled == 1)

        edge = settings.edgeDetectionEffect
        edge.setStrength(0)
        settings.edgeDetectionEffect = edge
        #expect(settings.edgeDetectionEffect.enabled == false)
        #expect(settings.snapshot().colorSchemeParams.edgeDetectionEnabled == 0)
    }

    @Test("Convolution validates explicit kernel sizes and survives scene persistence")
    func convolutionRoundTripAndValidation() throws {
        var convolution = ConvolutionEffect.sharpen
        convolution.kernelSize = 5
        convolution.kernelText = Array(repeating: "1", count: 25).joined(separator: " ")
        #expect(convolution.parsedKernel.isValid)
        #expect(convolution.parsedKernel.values.count == 25)

        convolution.kernelText = Array(repeating: "1", count: 24).joined(separator: " ")
        #expect(!convolution.parsedKernel.isValid)
        #expect(convolution.parsedKernel.error?.contains("25 values") == true)
        #expect(!convolution.isActive)

        convolution.kernelText = "0 -1 0\n-1 5 -1\n0 -1 0"
        convolution.kernelSize = 3
        convolution.setStrength(0.65)

        let settings = RenderSettings()
        settings.convolutionEffect = convolution
        let encoded = try JSONEncoder().encode(
            FractalPreset.fromSettings(settings, name: "Convolution")
        )
        let decoded = try JSONDecoder().decode(FractalPreset.self, from: encoded)

        #expect(decoded.convolutionEffect?.kernelSize == 3)
        #expect(decoded.convolutionEffect?.kernelText == convolution.kernelText)
        #expect(abs((decoded.convolutionEffect?.strength ?? -1) - 0.65) < 1e-5)

        let fresh = RenderSettings()
        decoded.apply(to: fresh)
        #expect(fresh.convolutionEffect.isActive)
        #expect(fresh.convolutionEffect.parsedKernel.values == [0, -1, 0, -1, 5, -1, 0, -1, 0])
    }

    @Test("Bound to Space survives scene encode/decode/apply")
    func boundToSpaceRoundTrips() throws {
        let settings = RenderSettings()
        settings.fractalType = .mandelbox
        settings.boundToSpaceEnabled = true
        settings.boundToSpaceMode = BoundToSpaceMode.ceilingOpen.rawValue
        settings.boundSpaceWidth = 5.5

        let preset = FractalPreset.fromSettings(settings, name: "Room")
        let decoded = try JSONDecoder().decode(
            FractalPreset.self, from: try JSONEncoder().encode(preset))

        #expect(decoded.boundToSpaceEnabled == true)

        let fresh = RenderSettings()
        fresh.fractalType = .mandelbox
        fresh.boundToSpaceEnabled = false
        decoded.apply(to: fresh)

        #expect(fresh.boundToSpaceEnabled == true)
        #expect(fresh.boundToSpaceMode == BoundToSpaceMode.ceilingOpen.rawValue)
        #expect(abs(fresh.boundSpaceWidth - 5.5) < 1e-5)
        #expect(fresh.snapshot().resolvedBoundToSpaceMode == 2)
    }

    @Test("Bounding SHAPE (size + Inner Shadow depth + fog mode + enable) survives fromSettings → encode → decode → scene-load apply")
    func boundingShapeRoundTrip() throws {
        // The "Jelly bowl" case: a scene authored with bounding size 1.2 and
        // Inner Shadow at 50% must restore exactly on load. Proven through the
        // SCENE-LOAD path (includePerformance: false) — the path a scene switch
        // actually uses — since the bounding-shape block lives outside that gate.
        let settings = RenderSettings()
        settings.fractalType = .mandelbox
        settings.boundingSphereSkipEnabled = true          // default false
        settings.boundingShapeRadius = 1.2                 // "1.2 bounding size", default 6.0
        settings.boundingShapeFogMode = BoundingFogMode.innerShadow.rawValue
        settings.boundingShapeShadowDepth = 0.5            // "inner shadow at 50%", default 0.35
        settings.boundingShapeType = SafetyBubbleShapePreset.icosahedron.storedValue

        let preset = FractalPreset.fromSettings(settings, name: "Jelly bowl")
        let data = try JSONEncoder().encode(preset)
        let decoded = try JSONDecoder().decode(FractalPreset.self, from: data)

        #expect(decoded.boundingShapeEnabled == true)
        #expect(abs((decoded.boundingShapeRadius ?? -1) - 1.2) < 1e-5)
        #expect(decoded.boundingShapeFogMode == BoundingFogMode.innerShadow.rawValue)
        #expect(abs((decoded.boundingShapeShadowDepth ?? -1) - 0.5) < 1e-5)
        #expect(decoded.boundingShapeType == SafetyBubbleShapePreset.icosahedron.storedValue)

        let fresh = RenderSettings()
        fresh.fractalType = .mandelbox
        decoded.apply(to: fresh, includePerformance: false)   // the scene-switch path

        #expect(fresh.boundingSphereSkipEnabled == true)
        #expect(abs(fresh.boundingShapeRadius - 1.2) < 1e-5)
        #expect(fresh.boundingShapeFogMode == BoundingFogMode.innerShadow.rawValue)
        #expect(abs(fresh.boundingShapeShadowDepth - 0.5) < 1e-5)
        #expect(fresh.boundingShapeType == SafetyBubbleShapePreset.icosahedron.storedValue)
    }

    @Test("Containment mode round-trips: an Open scene stays UNBOUNDED on load")
    func containmentModeRoundTrip() throws {
        // A scene deliberately authored UNBOUNDED must NOT be forced back to
        // Bounded on load. The bounding-shape apply defaults an ABSENT flag to
        // `mixedModeScene == true`, so the saved explicit `false` is what keeps
        // a Mixed scene unbounded.
        let open = RenderSettings()
        open.fractalType = .mandelbox
        open.boundingSphereSkipEnabled = false   // no bounding shape

        let preset = FractalPreset.fromSettings(open, name: "Open")
        let decoded = try JSONDecoder().decode(
            FractalPreset.self, from: try JSONEncoder().encode(preset))

        // Explicit false is saved (not nil) so load can't fall back to the
        // Mixed→Bounded default.
        #expect(decoded.boundingShapeEnabled == false)

        let fresh = RenderSettings()
        fresh.fractalType = .mandelbox
        fresh.boundingSphereSkipEnabled = true           // a Bounded scene was live before
        decoded.apply(to: fresh, includePerformance: false)

        #expect(fresh.boundingSphereSkipEnabled == false, "Open scene must load unbounded, not forced back to Bounded")

        // And a Bounded scene loading afterward flips it back — no leak.
        let bounded = RenderSettings()
        bounded.fractalType = .mandelbox
        bounded.boundingSphereSkipEnabled = true
        let boundedDecoded = try JSONDecoder().decode(
            FractalPreset.self, from: try JSONEncoder().encode(
                FractalPreset.fromSettings(bounded, name: "Held")))
        boundedDecoded.apply(to: fresh, includePerformance: false)
        #expect(fresh.boundingSphereSkipEnabled == true)
    }

    @Test("Scene apply is ORDER-INDEPENDENT: loading A then B equals loading B fresh")
    func sceneApplyOrderIndependent() throws {
        // The user-visible bug this pins: "restoring scenes feels broken — it's
        // picking up things from the previous scene." Any field the capture
        // side writes conditionally (nil when default/off) combined with an
        // only-if-present apply() makes the result depend on what was loaded
        // BEFORE. This test loads a kitchen-sink scene A, then a plain scene B,
        // and demands the re-captured scene state be byte-identical to loading
        // B into fresh settings. Deliberate user-owned stickiness (safety
        // bubble, beta-gated hand effects) is deliberately NOT exercised here.
        let a = RenderSettings()
        a.fractalType = .mandelbox
        a.platformEnabled = false
        a.platformRadius = 1.1
        a.cellShadingEnabled = true
        a.cellShadingLevels = 6.0
        a.lightVariationRate = 0.3
        var beat = BeatFlashEffect(); beat.enabled = true; beat.intensity = 0.6
        a.beatFlashEffect = beat
        var polar = PolarRotationEffect(); polar.direction = .clockwise; polar.speed = 0.5
        a.polarRotationEffect = polar
        var julia = JuliaDriftEffect(); julia.enabled = true; julia.speed = 0.4
        a.juliaDriftEffect = julia
        a.boundToSpaceEnabled = true
        a.boundToSpaceMode = BoundToSpaceMode.wallsOpen.rawValue
        a.boundSpaceWidth = 6.0; a.boundSpaceDepth = 3.0; a.boundSpaceHeight = 3.2
        var twist = SpaceWarpOpValue(kind: .twist); twist.strength = 0.7
        var mirror = SpaceWarpOpValue(kind: .mirror); mirror.strength = 1.0
        a.spaceWarpStack = [twist, mirror]
        a.sphereProjectionBlend = 0.5
        a.sphereProjectionRadius = 1.4
        a.detailScale = 2.0
        a.targetDetailScale = 2.0
        a.worldRotation = simd_quatf(angle: 0.7, axis: SIMD3<Float>(0, 1, 0))
        a.colorMix = 0.8
        a.fractalScale = 2.4
        a.foldingLimit = 1.2
        a.sphereRadius = 0.4
        a.minDistance = 0.6
        let presetA = FractalPreset.fromSettings(a, name: "A")

        // Scene B: a plain, everything-default scene (like an older file).
        let presetB = FractalPreset.fromSettings(RenderSettings(), name: "B")

        let fixedID = UUID(uuidString: "00000000-0000-0000-0000-0000000000AB")!
        let fixedDate = Date(timeIntervalSince1970: 0)
        // Gradient stops (and similar value objects) mint a random UUID per
        // instance, so two semantically-identical defaults never byte-compare.
        // Strip every "id" key recursively before comparing.
        func scrubIDs(_ value: Any) -> Any {
            if var dict = value as? [String: Any] {
                dict.removeValue(forKey: "id")
                return dict.mapValues { scrubIDs($0) }
            }
            if let arr = value as? [Any] { return arr.map { scrubIDs($0) } }
            return value
        }
        func recapture(_ s: RenderSettings) throws -> (json: String, dict: [String: Any]) {
            let p = FractalPreset.fromSettings(s, name: "cmp", id: fixedID, createdAt: fixedDate)
            let data = try JSONEncoder().encode(p)
            let raw = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let dict = try #require(scrubIDs(raw) as? [String: Any])
            let canonical = try JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys])
            return (String(data: canonical, encoding: .utf8) ?? "", dict)
        }

        let fresh = RenderSettings()
        presetB.apply(to: fresh)
        let chained = RenderSettings()
        presetA.apply(to: chained)
        // Live gesture state from "before the load" must not survive it: zoom
        // and rotation offsets ride in manualOffset* even outside animation
        // playback, which was the main "never restores the same way" leak.
        chained.manualOffsetDetailScale = 1.5
        chained.manualOffsetMinDistance = 0.4
        chained.manualRotationOffset = simd_quatf(angle: 0.5, axis: SIMD3<Float>(1, 0, 0))
        presetB.apply(to: chained)
        #expect(chained.manualOffsetDetailScale == 0)
        #expect(chained.manualOffsetMinDistance == 0)

        // Same demand for an OLD scene file with none of the newer keys: after
        // the kitchen-sink scene, loading it must land on the same state as
        // loading it into fresh settings.
        let legacyJSON = """
        {
          "id": "00000000-0000-0000-0000-0000000000CE",
          "name": "Old",
          "createdAt": 0,
          "fractalIterations": 9,
          "maxRaySteps": 64,
          "colorMix": 0.5,
          "colorIterations": 8,
          "position": [0, 0, -1.2],
          "scale": 1,
          "fractalType": "mandelbox",
          "minDistance": 0.8,
          "fractalScale": 2.8,
          "foldingLimit": 1.0,
          "sphereRadius": 0.5
        }
        """
        let legacy = try JSONDecoder().decode(FractalPreset.self, from: Data(legacyJSON.utf8))
        let legacyFresh = RenderSettings()
        legacy.apply(to: legacyFresh)
        let legacyChained = RenderSettings()
        presetA.apply(to: legacyChained)
        legacy.apply(to: legacyChained)

        func expectNoLeak(_ fresh: (json: String, dict: [String: Any]),
                          _ chained: (json: String, dict: [String: Any]),
                          label: String) {
            guard fresh.json != chained.json else { return }
            // Name exactly which fields depended on load order.
            let keys = Set(fresh.dict.keys).union(chained.dict.keys).sorted()
            var leaks: [String] = []
            for k in keys {
                let lhs = fresh.dict[k].map { "\($0)" } ?? "∅"
                let rhs = chained.dict[k].map { "\($0)" } ?? "∅"
                if lhs != rhs { leaks.append("\(k): fresh=\(lhs) afterA=\(rhs)") }
            }
            Issue.record("""
                [\(label)] scene apply leaked \(leaks.count) field(s) from the \
                previously loaded scene:\n\(leaks.joined(separator: "\n"))
                """)
        }
        expectNoLeak(try recapture(fresh), try recapture(chained), label: "current-format B")
        expectNoLeak(try recapture(legacyFresh), try recapture(legacyChained), label: "legacy B")
    }

    @Test("Composable Transformations STACK survives fromSettings → encode → decode → apply (order + per-op params)")
    func transformationsStackRoundTrip() throws {
        let settings = RenderSettings()
        settings.fractalType = .mandelbulb

        var sphere = SpaceWarpOpValue(kind: .sphereFold)
        sphere.strength = 0.8; sphere.p1 = 0.4; sphere.p2 = 1.7
        var twist = SpaceWarpOpValue(kind: .twist)
        twist.axis = SIMD3<Float>(0.2, 0.5, -0.8)
        var box = SpaceWarpOpValue(kind: .boxFold); box.p2 = 1   // Hall of Mirrors toggle on
        var cox = SpaceWarpOpValue(kind: .coxeter); cox.p1 = 5; cox.p2 = 3
        var plane = SpaceWarpOpValue(kind: .planeFold); plane.p1 = 0.5; plane.axis = SIMD3<Float>(1, -1, 0)
        plane.isEnabled = false   // disabled-state must survive too
        let groupID = UUID()
        box.groupID = groupID; box.groupIterations = 5; box.groupMode = .repeatOutput
        sphere.groupID = groupID; sphere.groupIterations = 5; sphere.groupMode = .repeatOutput
        settings.spaceWarpStack = [box, sphere, twist, cox, plane]   // every recent kind, ordered

        let preset = FractalPreset.fromSettings(settings, name: "Stack")
        #expect(preset.spaceWarpOps?.count == 5)

        let data = try JSONEncoder().encode(preset)
        let decoded = try JSONDecoder().decode(FractalPreset.self, from: data)
        #expect(decoded.spaceWarpOps?.count == 5)
        #expect(decoded.spaceWarpOps?[0].type == SpaceWarpKind.boxFold.rawValue)   // order preserved
        #expect(decoded.spaceWarpOps?[1].type == SpaceWarpKind.sphereFold.rawValue)
        #expect(abs((decoded.spaceWarpOps?[1].strength ?? -1) - 0.8) < 1e-5)
        #expect(decoded.spaceWarpOps?[0].groupID == decoded.spaceWarpOps?[1].groupID)
        #expect(decoded.spaceWarpOps?[0].groupIterations == 5)
        #expect(decoded.spaceWarpOps?[0].effectiveGroupMode == .repeatOutput)

        let fresh = RenderSettings()
        fresh.fractalType = .mandelbulb
        decoded.apply(to: fresh)
        #expect(fresh.spaceWarpStack.count == 5)
        #expect(fresh.spaceWarpStack[1].type == SpaceWarpKind.sphereFold.rawValue)
        #expect(abs(fresh.spaceWarpStack[1].p2 - 1.7) < 1e-5)
        #expect(abs(fresh.spaceWarpStack[2].axis.z - (-0.8)) < 1e-5)
        #expect(abs(fresh.spaceWarpStack[0].p2 - 1) < 1e-5)              // Hall of Mirrors toggle
        #expect(fresh.spaceWarpStack[3].type == SpaceWarpKind.coxeter.rawValue)
        #expect(abs(fresh.spaceWarpStack[3].p1 - 5) < 1e-5 && abs(fresh.spaceWarpStack[3].p2 - 3) < 1e-5)  // {5,3}
        #expect(fresh.spaceWarpStack[4].type == SpaceWarpKind.planeFold.rawValue)
        #expect(fresh.spaceWarpStack[4].isEnabled == false)             // disabled state preserved
        #expect(fresh.spaceWarpStack[0].groupID == fresh.spaceWarpStack[1].groupID)
        #expect(fresh.spaceWarpStack[0].effectiveGroupIterations == 5)

        // Load is AUTHORITATIVE: a scene with no transforms clears a live stack.
        let emptyPreset = FractalPreset.fromSettings(RenderSettings(), name: "Empty")
        #expect(emptyPreset.spaceWarpOps == nil)
        emptyPreset.apply(to: fresh)
        #expect(fresh.spaceWarpStack.isEmpty)   // previous scene's transforms don't leak through
    }

    @Test("WarpCatalog is the single source of truth: one descriptor per kind, valid GPU bridge")
    func warpCatalogCoverage() throws {
        // Every kind resolves to a descriptor with a non-empty GPU apply fn.
        for kind in SpaceWarpKind.allCases {
            let d = kind.descriptor
            #expect(d.kind == kind)
            #expect(!d.gpuApplyFn.isEmpty)
            #expect(!d.displayName.isEmpty)
        }
        // Catalog covers exactly the enum (no orphan / missing entries).
        #expect(WarpCatalog.all.count == SpaceWarpKind.allCases.count)
        // The new radial family is present with the expected GPU bridge.
        #expect(SpaceWarpKind.scaleRepeat.descriptor.gpuApplyFn == "warpScaleRepeat")
        #expect(SpaceWarpKind.scaleRepeat.descriptor.gpuDEScaleFn == "warpScaleRepeatDEScale")
        #expect(SpaceWarpKind.shells.descriptor.gpuDEScaleFn == "warpShellsDEScale")  // 1 unless an offset pushes the core outward
        #expect(SpaceWarpKind.compressionShells.descriptor.gpuApplyFn == "warpCompressionShells")
        #expect(SpaceWarpKind.compressionShells.descriptor.gpuDEScaleFn == "warpCompressionShellsDEScale")
        #expect(SpaceWarpKind.mandelboxStep.descriptor.gpuApplyFn == "warpMandelboxStep")
    }

    @Test("Pack recipes have stable identity, declared requirements, and fresh ops")
    func warpRecipePackSeam() {
        let recipes = WarpCatalog.recipes
        #expect(recipes.map(\.id.rawValue) == [
            "core.icosahedral-bloom",
            "core.menger-blocks",
            "core.kaleido-tunnel",
            "core.nested-spheres",
            "core.sierpinski-web",
        ])
        #expect(Set(recipes.map(\.id)).count == recipes.count)
        #expect(recipes.map(\.requiredKinds) == [
            [.icosahedralCut, .sphereFold, .scaleRepeat],
            [.mengerFold, .scale, .offsetFold],
            [.tiling, .kaleidoscope, .twist],
            [.inversion, .shells, .mirror],
            [.planeFold, .scale],
        ])

        for recipe in recipes {
            let first = recipe.instantiate(ifAllowed: { _ in true })!
            let second = recipe.instantiate(ifAllowed: { _ in true })!
            #expect(Set(first.map(\.kind)) == Set(recipe.requiredKinds))
            #expect(Set(recipe.requiredKinds).count == recipe.requiredKinds.count)
            #expect(Set(first.map(\.id)).isDisjoint(with: Set(second.map(\.id))))
        }

        #expect(WarpCatalog.randomStack(from: []).map(\.isEmpty) == nil)
        for _ in 0..<20 {
            let stack = WarpCatalog.randomStack(from: [.twist])
            #expect(stack?.count ?? 0 >= 2)
            #expect(stack?.allSatisfy { $0.kind == .twist } == true)
        }
    }

    @Test("cSpaceWarpStack packs enabled ops in order, drops disabled, caps at kMaxSpaceWarpOps")
    func spaceWarpStackPacking() throws {
        var disabled = SpaceWarpOpValue(kind: .twist); disabled.isEnabled = false
        var kept = SpaceWarpOpValue(kind: .boxFold); kept.p1 = 1.25
        let packed = cSpaceWarpStack(from: [disabled, kept])
        #expect(packed.count == 1)   // disabled dropped
        withUnsafePointer(to: packed.ops) { tuplePtr in
            tuplePtr.withMemoryRebound(to: SpaceWarpOp.self, capacity: Int(kMaxSpaceWarpOps)) { base in
                #expect(base[0].type == SpaceWarpKind.boxFold.rawValue)
                #expect(abs(base[0].p1 - 1.25) < 1e-5)
            }
        }
        // Overfilling caps at kMaxSpaceWarpOps. (Use inversion: identical inversions
        // are NOT fusable, so the simplifier can't collapse them out from under the cap.)
        let many = (0..<(Int(kMaxSpaceWarpOps) + 4)).map { _ in SpaceWarpOpValue(kind: .inversion) }
        #expect(cSpaceWarpStack(from: many).count == kMaxSpaceWarpOps)

        // A deconstructed Mandelbox recurrence occupies three packed ops regardless
        // of iteration count; the first op carries group length + repeat count.
        let recurrence = warpGroup([
            warpOp(.boxFold, p1: 1.0),
            warpOp(.sphereFold, strength: 1.0, p1: 0.5, p2: 1.0),
            warpOp(.scale, strength: -1.5),
        ], iterations: 6, mode: .mandelboxRecurrence)
        let packedRecurrence = cSpaceWarpStack(from: recurrence)
        #expect(packedRecurrence.count == 3)
        withUnsafePointer(to: packedRecurrence.ops) { tuplePtr in
            tuplePtr.withMemoryRebound(to: SpaceWarpOp.self, capacity: Int(kMaxSpaceWarpOps)) { base in
                #expect(base[0].type == SpaceWarpKind.boxFold.rawValue)
                #expect((base[0].groupControl & 0xff) == 3)
                #expect(((base[0].groupControl >> 8) & 0xff) == 6)
                #expect((base[0].groupControl & (1 << 16)) != 0)
                #expect(base[1].type == SpaceWarpKind.sphereFold.rawValue)
                #expect(abs(base[1].p1 - 0.25) < 1e-5) // min radius pre-squared
                #expect(base[2].type == SpaceWarpKind.scale.rawValue)
                #expect(abs(base[2].strength - (-1.5)) < 1e-5)
            }
        }
    }

    @Test("Current primitive scenes preserve authored dimensions through file round trips")
    func primitiveDimensionsRoundTrip() throws {
        for kind in FractalPrimitiveKind.allCases {
            let settings = RenderSettings()
            settings.fractalType = .constructionPrimitive
            var params = kind.bundledFormulaParams
            FormulaCatalog.setParam(&params, index: 1, value: 3.25)
            FormulaCatalog.setParam(&params, index: 2, value: 0.65)
            settings.formulaParams = params
            let preset = FractalPreset.fromSettings(settings, name: kind.name, embeddedFormula: kind.formula)
            let restored = try SceneFileCodec.decode(FractalPreset.self,
                from: SceneFileCodec.encode(preset, encoder: JSONEncoder()), decoder: JSONDecoder())
            #expect(restored.formulaParamValues?[0] == Float(kind.selector))
            #expect(restored.formulaParamValues?[1] == 3.25)
            #expect(restored.formulaParamValues?[2] == 0.65)
            #expect(restored.sceneState?.geometry.formulaParams.params.1 == 3.25)
            #expect(restored.sceneState?.geometry.formulaParams.params.2 == 0.65)
        }
    }

    @Test("Legacy primitive dimensions migrate once, including both box dimensions")
    func legacyPrimitiveDimensionsRoundTrip() throws {
        let settings = RenderSettings()
        settings.fractalType = .custom
        var params = FractalTypeDescriptor.baseFormulaParams()
        FormulaCatalog.setParam(&params, index: 0, value: 4.5)
        FormulaCatalog.setParam(&params, index: 1, value: 0.7)
        settings.formulaParams = params
        var preset = FractalPreset.fromSettings(settings, name: "Legacy box",
                                               embeddedFormula: FractalPrimitiveKind.box.formula)
        // A second decode must preserve the migrated layout rather than shifting it again.
        for _ in 0..<2 {
            preset = try JSONDecoder().decode(FractalPreset.self, from: JSONEncoder().encode(preset))
            #expect(preset.formulaParamValues?[0] == 1)
            #expect(preset.formulaParamValues?[1] == 4.5)
            #expect(preset.formulaParamValues?[2] == 0.7)
            #expect(preset.sceneState?.geometry.formulaParams.params.1 == 4.5)
            #expect(preset.sceneState?.geometry.formulaParams.params.2 == 0.7)
        }
    }

    @Test("Legacy runtime-compiled primitive scenes migrate to the precompiled type")
    func constructionPrimitiveSceneMigration() throws {
        let settings = RenderSettings()
        settings.fractalType = .custom
        var legacyParams = FractalTypeDescriptor.baseFormulaParams()
        FormulaCatalog.setParam(&legacyParams, index: 0, value: 3.75)
        settings.formulaParams = legacyParams
        let preset = FractalPreset.fromSettings(
            settings,
            name: "Legacy construction",
            embeddedFormula: FractalPrimitiveKind.mandelboxSeed.formula
        )

        let encoded = try JSONEncoder().encode(preset)
        let legacyJSON = try #require(String(data: encoded, encoding: .utf8))
            .replacingOccurrences(of: "constructionPrimitive", with: "custom")
        let migrated = try JSONDecoder().decode(
            FractalPreset.self,
            from: try #require(legacyJSON.data(using: .utf8))
        )

        #expect(migrated.fractalType == .constructionPrimitive)
        #expect(migrated.sceneState?.geometry.fractalType == .constructionPrimitive)
        #expect(migrated.formulaParamValues?[0] == 4)
        #expect(migrated.formulaParamValues?[1] == 3.75)
        #expect(migrated.sceneState?.geometry.formulaParams.params.1 == 3.75)
    }

    @Test("Primitive scenes embedding an older payload revision restore as the primitive, not .custom")
    func stalePayloadPrimitiveSceneRestores() throws {
        // The box payload exactly as embedded by builds before its roundness
        // clamp gained the `size` upper bound (commit 56d01f55) — i.e. what sits
        // in a user's saved scenes and auto-saved last session today. Decode
        // must recognize it through the historical trust ledger; if it doesn't,
        // the else-branch rewrites fractalType to `.custom` and the restore
        // path refuses the scene ("Custom scenes are experimental") even though
        // the user only ever saved a bundled primitive.
        var stale = FractalPrimitiveKind.box.formula
        stale.metalSource = stale.metalSource.replacingOccurrences(
            of: "float roundness = min(max(fp.params[1], 0.0f), size);",
            with: "float roundness = max(fp.params[1], 0.0f);"
        )
        #expect(stale.sourceHash != FractalPrimitiveKind.box.formula.sourceHash)

        let settings = RenderSettings()
        settings.fractalType = .constructionPrimitive
        settings.formulaParams = FractalPrimitiveKind.box.bundledFormulaParams
        let preset = FractalPreset.fromSettings(
            settings,
            name: "Stale box payload",
            embeddedFormula: stale
        )

        // A save no longer writes a built-in primitive's code, so the file an
        // earlier build wrote is rebuilt by putting the payload back in.
        var file = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(preset)) as? [String: Any])
        #expect(file["embeddedFormula"] == nil)
        file["embeddedFormula"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(stale))
        let restored = try JSONDecoder().decode(
            FractalPreset.self,
            from: try JSONSerialization.data(withJSONObject: file)
        )

        #expect(restored.fractalType == .constructionPrimitive)
        #expect(restored.sceneState?.geometry.fractalType == .constructionPrimitive)
        #expect(restored.embeddedFormula?.bundledConstructionPrimitiveKind == .box)
        // Saved again, it is a plain primitive scene.
        let resaved = try JSONDecoder().decode(FractalPreset.self, from: try JSONEncoder().encode(restored))
        #expect(resaved.embeddedFormula == nil)
        #expect(resaved.fractalType == .constructionPrimitive)
        #expect(resaved.formulaParamValues == restored.formulaParamValues)
        #expect(restored.formulaParamValues?[0] == 1)   // box selector
        #expect(restored.formulaParamValues?[1] == 1.0) // canonical half size
    }

    @Test("Orientation and placement controls: old scenes keep their look, authored values bake and round-trip")
    func lateTransformControls() throws {
        func packed(_ v: SpaceWarpOpValue) -> SpaceWarpOp {
            let stack = cSpaceWarpStack(from: [v])
            return withUnsafePointer(to: stack.ops) { tuplePtr in
                tuplePtr.withMemoryRebound(to: SpaceWarpOp.self, capacity: Int(kMaxSpaceWarpOps)) { $0[0] }
            }
        }
        func axis(_ op: SpaceWarpOp) -> SIMD3<Float> { SIMD3(op.axisX, op.axisY, op.axisZ) }
        // A scene saved before these controls existed: `axis` and `p2` hold
        // values the transform never read.
        func legacy(_ kind: SpaceWarpKind) throws -> SpaceWarpOpValue {
            let json = #"{"id":"\#(UUID().uuidString)","type":\#(kind.rawValue),"strength":1,"p1":2,"p2":0.37,"axis":[0.3,0.4,0.5],"isEnabled":true}"#
            return try JSONDecoder().decode(SpaceWarpOpValue.self, from: Data(json.utf8))
        }
        func roundTrip(_ op: SpaceWarpOpValue) throws -> SpaceWarpOpValue {
            try JSONDecoder().decode(SpaceWarpOpValue.self, from: JSONEncoder().encode(op))
        }

        // Kaleidoscope: vertical spine, no rotation.
        var kal = try legacy(.kaleidoscope)
        #expect(kal.axis == SIMD3<Float>(0, 1, 0))
        #expect(kal.p2 == 0)
        #expect(axis(packed(kal)) == SIMD3<Float>(0, 1, 0))
        #expect(packed(kal).p2 == 0)
        kal.axis = SIMD3<Float>(2, 0, 0)
        kal.p2 = 90
        #expect(simd_distance(axis(packed(kal)), SIMD3<Float>(1, 0, 0)) < 1e-6)
        #expect(abs(packed(kal).p2 - .pi / 2) < 1e-6)
        #expect(try roundTrip(kal) == kal)
        // A spine pointing straight down is leaned off the shader's singular pole.
        kal.axis = SIMD3<Float>(0, -1, 0)
        let down = axis(packed(kal))
        #expect(down.y > -1 && down.y < -0.999)
        #expect(abs(simd_length(down) - 1) < 1e-5)

        // Tube Fold: vertical tubes until the axis is aimed.
        var tube = try legacy(.circle)
        #expect(axis(packed(tube)) == SIMD3<Float>(0, 1, 0))
        tube.axis = SIMD3<Float>(0, 0, 3)
        #expect(simd_distance(axis(packed(tube)), SIMD3<Float>(0, 0, 1)) < 1e-6)
        #expect(try roundTrip(tube).axis == tube.axis)

        // Sphere Inversion: centred on the origin; the centre is used raw.
        var inversion = try legacy(.inversion)
        #expect(axis(packed(inversion)) == .zero)
        inversion.axis = SIMD3<Float>(0.5, -1.5, 2)
        #expect(axis(packed(inversion)) == SIMD3<Float>(0.5, -1.5, 2))
        #expect(packed(inversion).p1 == 4)   // R² still baked
        #expect(try roundTrip(inversion).axis == inversion.axis)

        // Tiling: cubic cells; a proportion at zero stops that axis repeating.
        var tiling = try legacy(.tiling)
        #expect(axis(packed(tiling)) == SIMD3<Float>(2, 2, 2))
        tiling.axis = SIMD3<Float>(1, 0, 0.5)
        #expect(axis(packed(tiling)) == SIMD3<Float>(2, 0, 1))
        #expect(try roundTrip(tiling).axis == tiling.axis)

        #expect(packed(tiling).p2 == 0)      // plain cells until Mirror Cells is on
        tiling.p2 = 1
        #expect(packed(tiling).p2 == 1)
        #expect(try roundTrip(tiling).p2 == 1)

        // Mirror Fold: every axis folds fully; each share is used raw.
        var mirror = try legacy(.mirror)
        #expect(axis(packed(mirror)) == SIMD3<Float>(1, 1, 1))
        mirror.axis = SIMD3<Float>(1, 0, 0.5)
        #expect(axis(packed(mirror)) == SIMD3<Float>(1, 0, 0.5))
        #expect(try roundTrip(mirror).axis == mirror.axis)
        // Only two complete folds are one fold.
        var whole = SpaceWarpOpValue(kind: .mirror)
        whole.strength = 1
        var partial = whole
        partial.axis = SIMD3<Float>(1, 0, 1)
        #expect(SpaceWarpStackSimplifier.simplify([whole, whole]).count == 1)
        #expect(SpaceWarpStackSimplifier.simplify([whole, partial]).count == 2)

        // Box Fold: a cube of the Fold Limit; the proportions stretch it.
        var box = try legacy(.boxFold)
        #expect(axis(packed(box)) == SIMD3<Float>(2, 2, 2))
        box.axis = SIMD3<Float>(0.5, 1, 1.5)
        #expect(axis(packed(box)) == SIMD3<Float>(1, 2, 3))
        #expect(try roundTrip(box).axis == box.axis)

        // Mandelbox Step: fixed radius 1; Min Radius stays below a smaller one.
        var step = try legacy(.mandelboxStep)
        #expect(packed(step).axisX == 1)
        #expect(packed(step).p2 == Float(0.37) * Float(0.37))
        step.axis.x = 0.25
        #expect(packed(step).axisX == 0.0625)
        #expect(packed(step).p2 < packed(step).axisX)
        #expect(try roundTrip(step).axis.x == 0.25)

        // Compression Shells: half of each region is flat.
        var compression = try legacy(.compressionShells)
        #expect(packed(compression).axisX == 0.5)
        #expect(packed(compression).axisY == 3)
        compression.axis.x = 0.25
        #expect(packed(compression).axisX == 0.25)
        #expect(packed(compression).axisY == 2)
        #expect(try roundTrip(compression).axis.x == 0.25)

        // Scale Repeat: no zoom phase; the phase is a fraction of an octave and wraps.
        var droste = try legacy(.scaleRepeat)
        #expect(packed(droste).p2 == 0)
        droste.p2 = 0.25
        #expect(packed(droste).p2 == 0.25)
        #expect(try roundTrip(droste).p2 == 0.25)
        droste.p2 = 1
        #expect(packed(droste).p2 == 0)

        // Shells: no offset; the offset is a fraction of the spacing and wraps.
        var shells = try legacy(.shells)
        #expect(packed(shells).p2 == 0)
        shells.p2 = 0.25
        #expect(abs(packed(shells).p2 - 0.5) < 1e-6)
        #expect(try roundTrip(shells).p2 == 0.25)
        shells.p2 = 1
        #expect(packed(shells).p2 == 0)

        // Icosahedral Space Cut: source angle zero, then live like Coxeter's.
        var ico = try legacy(.icosahedralCut)
        #expect(packed(ico).axisZ == 0)
        ico.axis.z = 0.6
        #expect(packed(ico).axisZ == 0.6)
        #expect(try roundTrip(ico).axis.z == 0.6)

        // Older builds still find the untouched `axis` in a re-saved scene.
        let resaved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(tiling)) as? [String: Any]
        #expect((resaved?["axis"] as? [Double])?.count == 3)
        #expect(abs(((resaved?["axis"] as? [Double])?[0] ?? 0) - 0.3) < 1e-6)

        // The new sliders reach the editor, the radial menu and music mapping
        // through the one descriptor.
        #expect(SpaceWarpKind.kaleidoscope.musicFields == [.strength, .param1, .param2, .axisX, .axisY, .axisZ])
        #expect(SpaceWarpKind.tiling.range(for: .axisX) == 0...2)
        #expect(SpaceWarpKind.inversion.range(for: .axisY) == -2...2)
        #expect(SpaceWarpKind.icosahedralCut.musicFields == [.strength, .axisZ])
        #expect(SpaceWarpOpValue(kind: .tiling).axis == SIMD3<Float>(1, 1, 1))
        #expect(SpaceWarpKind.mandelboxStep.musicFields == [.strength, .param1, .param2, .axisX])
        #expect(SpaceWarpKind.mandelboxStep.musicFieldLabel(.axisX) == "Fixed Radius")
    }

    @Test("Rotate and Move pack as rigid motions and only a zero angle is an identity")
    func rigidTransforms() throws {
        func packed(_ ops: [SpaceWarpOpValue]) -> [SpaceWarpOp] {
            let stack = cSpaceWarpStack(from: ops)
            return withUnsafePointer(to: stack.ops) { tuplePtr in
                tuplePtr.withMemoryRebound(to: SpaceWarpOp.self, capacity: Int(kMaxSpaceWarpOps)) {
                    Array(UnsafeBufferPointer(start: $0, count: Int(stack.count)))
                }
            }
        }
        var rotate = SpaceWarpOpValue(kind: .rotate)
        rotate.axis = SIMD3<Float>(0, 0, 4)
        rotate.strength = 90
        var op = try #require(packed([rotate]).first)
        #expect(op.type == 20)
        #expect(abs(op.p1) < 1e-6 && abs(op.p2 - 1) < 1e-6)
        #expect(SIMD3(op.axisX, op.axisY, op.axisZ) == SIMD3<Float>(0, 0, 1))
        // The angle is the audio-driven field: its cosine and sine follow it
        // even though the slot's other operands are reused.
        var packer = SpaceWarpStackPacker()
        _ = packer.pack([rotate])
        rotate.applyAudioDelta(-270, field: .strength)
        #expect(rotate.strength == -180)
        let turned = packer.pack([rotate]).ops.0
        #expect(abs(turned.p1 + 1) < 1e-6 && abs(turned.p2) < 1e-6)
        rotate.strength = 0
        #expect(packed([rotate]).isEmpty)

        var move = SpaceWarpOpValue(kind: .translate)
        move.axis = SIMD3<Float>(0.5, -2, 0)
        op = try #require(packed([move]).first)
        #expect(op.type == 21)
        #expect(SIMD3(op.axisX, op.axisY, op.axisZ) == SIMD3<Float>(0.5, -2, 0))
        move.strength = 0
        #expect(packed([move]).isEmpty)

        rotate.strength = 30
        move.strength = 1
        #expect(spaceWarpTypeMask([rotate, move]) == (1 << 20) | (1 << 21))
        #expect(spaceWarpTypeMask(packed: cSpaceWarpStack(from: [rotate, move])) == (1 << 20) | (1 << 21))
        #expect(SpaceWarpKind.rotate.descriptor.gpuDEScaleFn == nil)
        #expect(SpaceWarpKind.translate.descriptor.gpuDEScaleFn == nil)
    }

    @Test("cSpaceWarpStack precomputes GPU-ready fields (axis-normalize, squares, log, π/N)")
    func spaceWarpPrecompute() throws {
        func packed(_ v: SpaceWarpOpValue) -> SpaceWarpOp {
            let stack = cSpaceWarpStack(from: [v])
            return withUnsafePointer(to: stack.ops) { tuplePtr in
                tuplePtr.withMemoryRebound(to: SpaceWarpOp.self, capacity: Int(kMaxSpaceWarpOps)) { $0[0] }
            }
        }
        // scaleRepeat: p1 = log(max(scale, 1.1)) — the win (per-step GPU log removed).
        var sr = SpaceWarpOpValue(kind: .scaleRepeat); sr.p1 = 2.0
        #expect(abs(packed(sr).p1 - logf(2.0)) < 1e-5)
        // compressionShells clamps its outer radius and relative region width.
        var cs = SpaceWarpOpValue(kind: .compressionShells); cs.p1 = 0.01; cs.p2 = 0.5
        let pcs = packed(cs)
        #expect(abs(pcs.p1 - 0.1) < 1e-5)
        #expect(abs(pcs.p2 - 0.12) < 1e-5)
        // kaleidoscope: p1 = π / max(round(segments), 2).
        var kal = SpaceWarpOpValue(kind: .kaleidoscope); kal.p1 = 6
        #expect(abs(packed(kal).p1 - Float.pi / 6) < 1e-5)
        // sphereFold: p1 = minR², p2 = maxR².
        var sf = SpaceWarpOpValue(kind: .sphereFold); sf.p1 = 0.5; sf.p2 = 1.0
        let psf = packed(sf)
        #expect(abs(psf.p1 - 0.25) < 1e-5)   // 0.5²
        #expect(abs(psf.p2 - 1.0) < 1e-5)    // 1.0²
        // inversion: p1 = R².
        var inv = SpaceWarpOpValue(kind: .inversion); inv.p1 = 1.0
        #expect(abs(packed(inv).p1 - 1.0) < 1e-5)
        // axis pre-normalized (so the GPU just loads it).
        var tw = SpaceWarpOpValue(kind: .twist); tw.axis = SIMD3<Float>(0, 3, 0)
        let pa = packed(tw)
        #expect(abs(pa.axisX) < 1e-5 && abs(pa.axisY - 1.0) < 1e-5 && abs(pa.axisZ) < 1e-5)
        #expect(pa.p2 == 1)
        tw.p2 = 1
        #expect(packed(tw).p2 == -1)
        var ripple = SpaceWarpOpValue(kind: .ripple)
        #expect(packed(ripple).p2 == 0)
        ripple.applyAudioDelta(90, field: .param2)
        #expect(abs(packed(ripple).p2 - .pi / 2) < 1e-5)
        // Coxeter {4,3} (octahedral): mirror normals packed as n1=(p1,p2), n2=(axisX,axisY).
        // π/4 → cos=sin=1/√2;  n2.y = −cos(π/3)/sin(π/4) = −0.5/(1/√2) = −1/√2;  n2.z = √(1−½) = 1/√2.
        var cox = SpaceWarpOpValue(kind: .coxeter)
        cox.p1 = 4; cox.p2 = 3; cox.axis.z = .pi / 4
        let pc = packed(cox)
        let invSqrt2 = 1 / sqrtf(2)
        #expect(abs(pc.p1 - (-invSqrt2)) < 1e-4)      // n1.x = −cos π/4
        #expect(abs(pc.p2 - invSqrt2) < 1e-4)         // n1.y =  sin π/4
        #expect(abs(pc.axisX - (-invSqrt2)) < 1e-4)   // n2.y
        #expect(abs(pc.axisY - invSqrt2) < 1e-4)      // n2.z
        #expect(abs(pc.axisZ - .pi / 4) < 1e-5)       // vertical source angle
        // Reflections are isometric, but a hyperbolic group's sphere mirror inverts.
        #expect(SpaceWarpKind.coxeter.descriptor.gpuDEScaleFn == "warpCoxeterDEScale")
        // The named cut is always the finite {5,3} icosahedral chamber. Ignore
        // stale scalar slots so saved scenes cannot silently change its geometry.
        var ico = SpaceWarpOpValue(kind: .icosahedralCut)
        ico.p1 = 4; ico.p2 = 4; ico.axis.z = .pi / 3
        let pi = packed(ico)
        var cox53 = SpaceWarpOpValue(kind: .coxeter); cox53.p1 = 5; cox53.p2 = 3
        let p53 = packed(cox53)
        #expect(pi.type == SpaceWarpKind.icosahedralCut.rawValue)
        #expect(abs(pi.p1 - p53.p1) < 1e-5 && abs(pi.p2 - p53.p2) < 1e-5)
        #expect(abs(pi.axisX - p53.axisX) < 1e-5 && abs(pi.axisY - p53.axisY) < 1e-5)
        #expect(abs(pi.axisZ - .pi / 3) < 1e-5) // its own Source Angle turns the fixed chamber
        #expect(SpaceWarpKind.icosahedralCut.family == .spaceCutting)
        #expect(SpaceWarpKind.icosahedralCut.descriptor.gpuApplyFn == "warpCoxeter")
        // Box Fold "Hall of Mirrors" option rides op.p2 untouched through precompute.
        var bf = SpaceWarpOpValue(kind: .boxFold); bf.p1 = 1.0; bf.p2 = 1
        let pbf = packed(bf)
        #expect(abs(pbf.p1 - 1.0) < 1e-5)   // fold limit precomputed (max(1,0.01))
        #expect(abs(pbf.p2 - 1.0) < 1e-5)   // toggle flag passes through
        #expect(SpaceWarpKind.boxFold.toggle != nil)
    }

    @Test("Old unused scalar slots leave distortion controls neutral and new edits survive a round trip")
    func distortionControlCompatibility() throws {
        for kind in [SpaceWarpKind.twist, .ripple] {
            let data = try JSONEncoder().encode(SpaceWarpOpValue(kind: kind))
            var legacy = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            legacy["p2"] = 35
            var op = try JSONDecoder().decode(SpaceWarpOpValue.self, from: JSONSerialization.data(withJSONObject: legacy))
            #expect(op.p2 == 0)
            op.p2 = kind == .twist ? 1 : -90
            let saved = try JSONEncoder().encode(op)
            let restored = try JSONDecoder().decode(SpaceWarpOpValue.self, from: saved)
            #expect(restored.p2 == op.p2)
        }
    }

    @Test("SpaceWarpStackSimplifier collapses only EXACT-equivalent adjacent ops")
    func spaceWarpSimplify() throws {
        func types(_ ops: [SpaceWarpOpValue]) -> [Int32] {
            SpaceWarpStackSimplifier.simplify(ops).map { $0.type }
        }
        func full(_ kind: SpaceWarpKind, p1: Float? = nil) -> SpaceWarpOpValue {
            var op = SpaceWarpOpValue(kind: kind); op.strength = 1.0
            if let p1 { op.p1 = p1 }
            return op
        }

        // R1 — identity ops (strength ≤ 0) are dropped.
        var dead = SpaceWarpOpValue(kind: .mirror); dead.strength = 0
        #expect(SpaceWarpStackSimplifier.simplify([dead, full(.twist)]).count == 1)

        // R2 — the full-strength mirror is exactly idempotent, including its DE.
        #expect(SpaceWarpStackSimplifier.simplify([full(.mirror), full(.mirror)]).count == 1)
        #expect(SpaceWarpStackSimplifier.simplify([full(.mirror), full(.mirror), full(.mirror)]).count == 1)
        // Radial folds have floating-point boundaries and small-radius behavior
        // that make real-number idempotence insufficient to remove an evaluation.
        #expect(SpaceWarpStackSimplifier.simplify([full(.shells), full(.shells)]).count == 2)
        #expect(SpaceWarpStackSimplifier.simplify([full(.scaleRepeat, p1: 2), full(.scaleRepeat, p1: 2)]).count == 2)
        // …but NOT when blended (mix at t<1 is not idempotent)…
        var half1 = SpaceWarpOpValue(kind: .mirror); half1.strength = 0.5
        var half2 = SpaceWarpOpValue(kind: .mirror); half2.strength = 0.5
        #expect(SpaceWarpStackSimplifier.simplify([half1, half2]).count == 2)
        // …and NOT when params differ (different self-similar octave size).
        #expect(SpaceWarpStackSimplifier.simplify([full(.scaleRepeat, p1: 2), full(.scaleRepeat, p1: 3)]).count == 2)

        // GUARD: kaleido and boxFold LOOK idempotent but are not — must stay separate.
        #expect(SpaceWarpStackSimplifier.simplify([full(.kaleidoscope), full(.kaleidoscope)]).count == 2)
        #expect(SpaceWarpStackSimplifier.simplify([full(.boxFold), full(.boxFold)]).count == 2)
        // GUARD: Coxeter's iterative fold isn't exactly idempotent — stays separate.
        #expect(SpaceWarpStackSimplifier.simplify([full(.coxeter), full(.coxeter)]).count == 2)

        // Twists must retain both DE updates even when their axes match exactly.
        var tA = SpaceWarpOpValue(kind: .twist); tA.strength = 0.6; tA.axis = SIMD3(0, 1, 0)
        var tB = SpaceWarpOpValue(kind: .twist); tB.strength = 0.6; tB.axis = SIMD3(0, 2, 0)  // same dir, longer
        #expect(SpaceWarpStackSimplifier.simplify([tA, tB]) == [tA, tB])
        var tC = SpaceWarpOpValue(kind: .twist); tC.axis = SIMD3(1, 0, 0)
        #expect(SpaceWarpStackSimplifier.simplify([tA, tC]).count == 2)   // different axis
        #expect(types([full(.mirror), full(.twist)]).count == 2)          // different kind

        // Order is preserved (warps don't commute) — only neighbours fuse.
        #expect(types([full(.mirror), full(.twist), full(.mirror)]) ==
                [SpaceWarpKind.mirror.rawValue, SpaceWarpKind.twist.rawValue, SpaceWarpKind.mirror.rawValue])

        // Idempotent: simplify∘simplify == simplify.
        let once = SpaceWarpStackSimplifier.simplify([full(.mirror), full(.mirror), tA, tB, dead])
        #expect(SpaceWarpStackSimplifier.simplify(once) == once)

        // End-to-end: the packed GPU buffer retains both twist evaluations.
        let packedTwist = cSpaceWarpStack(from: [tA, tB])
        #expect(packedTwist.count == 2)
        withUnsafePointer(to: packedTwist.ops) { tuplePtr in
            tuplePtr.withMemoryRebound(to: SpaceWarpOp.self, capacity: Int(kMaxSpaceWarpOps)) { base in
                #expect(base[0].type == SpaceWarpKind.twist.rawValue)
                #expect(base[0].strength == tA.strength)
                #expect(base[1].type == SpaceWarpKind.twist.rawValue)
                #expect(base[1].strength == tB.strength)
            }
        }
        #expect(cSpaceWarpStack(from: [full(.mirror), full(.mirror)]).count == 1)
    }

    @Test("Plane Fold (kIFS) precompute: normal normalized, distance passthrough, isometric")
    func planeFoldPrecompute() throws {
        var pf = SpaceWarpOpValue(kind: .planeFold)
        #expect(pf.axis == SIMD3<Float>(1, -1, 0))                 // diagonal default normal
        #expect(SpaceWarpKind.planeFold.usesAxis)                  // normal is user-aimed
        #expect(SpaceWarpKind.planeFold.descriptor.gpuDEScaleFn == nil)  // reflection → isometric
        pf.p1 = 0.5                                                // plane distance
        pf.axis = SIMD3<Float>(0, 0, 3)                            // non-unit → must normalize
        let stack = cSpaceWarpStack(from: [pf])
        let op = withUnsafePointer(to: stack.ops) { tuplePtr in
            tuplePtr.withMemoryRebound(to: SpaceWarpOp.self, capacity: Int(kMaxSpaceWarpOps)) { $0[0] }
        }
        #expect(abs(op.axisX) < 1e-5 && abs(op.axisY) < 1e-5 && abs(op.axisZ - 1.0) < 1e-5)  // unit normal
        #expect(abs(op.p1 - 0.5) < 1e-5)                           // distance unchanged
    }

    @Test("Transform-stack music targets resolve dynamically + fold into snapshot strength")
    func spaceWarpMusicTargets() throws {
        // Slot resolution + availability against the live stack depth.
        #expect(MusicReactiveTarget.spaceWarp0.spaceWarpSlot == 0)
        #expect(MusicReactiveTarget.spaceWarp3.spaceWarpSlot == 3)
        #expect(MusicReactiveTarget.glow.spaceWarpSlot == nil)
        #expect(MusicReactiveTarget.availableSpaceWarpCases(count: 3) == [.spaceWarp0, .spaceWarp1, .spaceWarp2])
        #expect(MusicReactiveTarget.availableSpaceWarpCases(count: 0).isEmpty)

        // DYNAMIC id: static is nil (so it stays out of the routed-node lockstep that
        // validateStartupRouting enforces), resolved one via parameterTargetID(for:).
        #expect(MusicReactiveTarget.spaceWarp2.parameterTargetID == nil)
        #expect(MusicReactiveTarget.spaceWarp2.parameterTargetID(for: .mandelbulb)
                == ParameterTargetID.SpaceWarp.opStrength(slot: 2))
        #expect(MusicReactiveTarget.spaceWarp0.category == .transform)
        #expect(MusicReactiveTarget.spaceWarp0.allowedRange == 0...1)

        // The engine publishes a per-slot offset; the snapshot folds it into op strength.
        func packedStrength0(_ s: RenderSettings) -> Float {
            withUnsafePointer(to: s.snapshot().spaceWarpStack.ops) { tuplePtr in
                tuplePtr.withMemoryRebound(to: SpaceWarpOp.self, capacity: Int(kMaxSpaceWarpOps)) { $0[0].strength }
            }
        }
        let settings = RenderSettings()
        var op = SpaceWarpOpValue(kind: .mirror); op.strength = 0.4
        settings.spaceWarpStack = [op]
        settings.setSpaceWarpAudioOffsets([SpaceWarpFieldKey(slot: 0, field: .strength): 0.5])
        #expect(abs(packedStrength0(settings) - 0.9) < 1e-5)   // 0.4 + 0.5, within range
        settings.setSpaceWarpAudioOffsets([:])                 // cleared → base restored
        #expect(abs(packedStrength0(settings) - 0.4) < 1e-5)
    }

    @Test("Coxeter diagram naming: {p,q} → spherical / Euclidean / hyperbolic")
    func coxeterDiagramNaming() throws {
        // Spherical (1/p + 1/q > 1/2) — the polyhedral families.
        #expect(coxeterSymmetryName(p: 3, q: 3) == "Tetrahedral")
        #expect(coxeterSymmetryName(p: 4, q: 3) == "Octahedral")
        #expect(coxeterSymmetryName(p: 3, q: 4) == "Octahedral")   // dual reads the same
        #expect(coxeterSymmetryName(p: 5, q: 3) == "Icosahedral")
        #expect(coxeterSymmetryName(p: 3, q: 5) == "Icosahedral")
        #expect(coxeterSymmetryName(p: 2, q: 6) == "Dihedral")
        // Euclidean (1/p + 1/q == 1/2) — the three flat tilings.
        #expect(coxeterSymmetryName(p: 4, q: 4) == "Euclidean")
        #expect(coxeterSymmetryName(p: 3, q: 6) == "Euclidean")
        #expect(coxeterSymmetryName(p: 6, q: 3) == "Euclidean")
        // Hyperbolic (1/p + 1/q < 1/2).
        #expect(coxeterSymmetryName(p: 7, q: 3) == "Hyperbolic")
        #expect(coxeterSymmetryName(p: 5, q: 4) == "Hyperbolic")
    }

    @Test("Older scenes without the new keys decode to nil and apply as DEFAULTS (authoritative reset)")
    func legacySceneResetsMissingFieldsToDefaults() throws {
        // A minimal flat scene with none of the newly-added keys (an older file).
        let json = """
        {
          "id": "00000000-0000-0000-0000-0000000000DD",
          "name": "Legacy",
          "createdAt": 0,
          "fractalIterations": 9,
          "maxRaySteps": 64,
          "colorMix": 0.5,
          "colorIterations": 8,
          "position": [0, 0, -1.2],
          "scale": 1,
          "fractalType": "mandelbox",
          "minDistance": 0.8,
          "fractalScale": 2.8,
          "foldingLimit": 1.0,
          "sphereRadius": 0.5
        }
        """
        let preset = try JSONDecoder().decode(FractalPreset.self, from: Data(json.utf8))
        #expect(preset.platformEnabled == nil)
        #expect(preset.cellShadingEnabled == nil)
        #expect(preset.lightVariationRate == nil)
        #expect(preset.beatFlashEffect == nil)
        #expect(preset.edgeDetectionEffect == nil)
        #expect(preset.safetyBubbleFadeWidth == nil)

        // Pre-seed non-default live values. Under the ORDER-INDEPENDENT apply
        // semantics (2026-07-04, "scene restore feels broken" fix) a legacy
        // preset RESETS missing fields to their declaration defaults — the
        // previous scene's look must never bleed into the loaded one. (The
        // safety bubble and beta-gated hand effects remain the documented
        // user-owned exceptions.)
        let settings = RenderSettings()
        settings.fractalType = .mandelbox
        settings.platformEnabled = false
        settings.cellShadingEnabled = true
        settings.lightVariationRate = 0.2
        settings.edgeDetectionEffect = .outline
        settings.boundToSpaceEnabled = true
        preset.apply(to: settings)

        #expect(settings.platformEnabled == true)              // default
        #expect(settings.cellShadingEnabled == false)          // default
        #expect(abs(settings.lightVariationRate - 0.5) < 1e-5) // default
        #expect(settings.edgeDetectionEffect == .off)          // default
        #expect(settings.boundToSpaceEnabled == false)         // default

        // Before edgeDetectionEffect had its own scene field, the dedicated
        // lighting preset was the persisted signal. It must still reconstruct
        // its outline rather than following the generic missing-field OFF path.
        var legacyEdgePreset = preset
        legacyEdgePreset.lightingPreset = .edgeDetection
        let edgeSettings = RenderSettings()
        legacyEdgePreset.apply(to: edgeSettings)
        #expect(edgeSettings.edgeDetectionEffect == .outline)

    }

    // The per-scene performance profile tests (cone-march gate,
    // recommended-quality floor, round-trip + authoritative reset) were removed
    // with the feature itself: scenes no longer carry or apply any
    // performance/quality overrides — every scene renders through the device's
    // own settings, identically.
}

@Suite("Transform music field-binding — back-compat + per-field fold")
struct SpaceWarpMusicFieldTests {

    // A mapping saved before `spaceWarpField` existed has no such key; it must decode
    // to `.strength` so old scenes behave exactly as before.
    @Test("MusicReactiveMapping without spaceWarpField decodes to .strength")
    func backCompatDecodeDefaultsToStrength() throws {
        let m = MusicReactiveMapping(target: .spaceWarp0, source: .bass, amount: 1, isEnabled: true)
        let data = try JSONEncoder().encode(m)
        var obj = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(obj["spaceWarpField"] != nil, "encode should emit the field key")
        obj.removeValue(forKey: "spaceWarpField")
        let stripped = try JSONSerialization.data(withJSONObject: obj)
        let decoded = try JSONDecoder().decode(MusicReactiveMapping.self, from: stripped)
        #expect(decoded.spaceWarpField == .strength)
    }

    @Test("A non-default spaceWarpField round-trips through Codable")
    func fieldRoundTrips() throws {
        var m = MusicReactiveMapping(target: .spaceWarp2, source: .treble, amount: 1, isEnabled: true)
        m.spaceWarpField = .param1
        let decoded = try JSONDecoder().decode(MusicReactiveMapping.self, from: JSONEncoder().encode(m))
        #expect(decoded.spaceWarpField == .param1)
    }

    @Test("applyAudioDelta writes the chosen field and clamps to its range")
    func foldAppliesToFieldAndClamps() {
        // Strength (ripple range 0…2).
        var op = SpaceWarpOpValue(kind: .ripple)
        op.strength = 0.5
        op.applyAudioDelta(0.3, field: .strength)
        #expect(abs(op.strength - 0.8) < 1e-5)
        op.applyAudioDelta(100, field: .strength)
        #expect(op.strength == 2.0)                 // clamped to strengthRange.upper

        // Param 1 (ripple Frequency, range 0.1…8, default 2).
        var op2 = SpaceWarpOpValue(kind: .ripple)
        op2.applyAudioDelta(1.0, field: .param1)
        #expect(abs(op2.p1 - 3.0) < 1e-5)

        // Axis component (range −1…1; twist default axis is (0,1,0)).
        var op3 = SpaceWarpOpValue(kind: .twist)
        op3.applyAudioDelta(0.5, field: .axisX)
        #expect(abs(op3.axis.x - 0.5) < 1e-5)
        op3.applyAudioDelta(5, field: .axisY)
        #expect(op3.axis.y == 1.0)                  // clamped to axis range upper
    }

    @Test("MusicReactiveMapping sanitizes runtime modulation inputs")
    func mappingSanitizesAmountsAndSmoothing() {
        var mapping = MusicReactiveMapping(
            target: .glow,
            source: .bass,
            amount: 99,
            isEnabled: true,
            smoothingWindow: 9,
            hybridCombo: -2
        )

        #expect(mapping.amount == 3.0)
        #expect(mapping.smoothingWindow == 2.0)
        #expect(mapping.hybridCombo == 0.0)

        mapping.amount = -99
        mapping.smoothingWindow = -9
        mapping.hybridCombo = 9
        mapping.sanitizeInPlace()

        #expect(mapping.amount == -3.0)
        #expect(mapping.smoothingWindow == 0.0)
        #expect(mapping.hybridCombo == 1.0)
    }

    @Test("RenderSettings music mappings drop duplicate targets during assignment")
    func renderSettingsMusicMappingsAreDeduplicated() {
        let settings = RenderSettings()
        settings.musicReactiveMappings = [
            MusicReactiveMapping(target: .glow, source: .bass, amount: 1, isEnabled: true),
            MusicReactiveMapping(target: .glow, source: .treble, amount: 2, isEnabled: true),
            MusicReactiveMapping(target: .fog, source: .mid, amount: 1, isEnabled: false)
        ]

        let mappings = settings.musicReactiveMappings
        #expect(mappings.map(\.target) == [.glow, .fog])
        #expect(mappings.first?.source == .bass)
    }

    @Test("Transform fields retain independent music mappings")
    func transformFieldMappingsUseFieldIdentity() {
        let settings = RenderSettings()
        let strength = MusicReactiveMapping(
            target: .spaceWarp0,
            source: .bass,
            amount: 1,
            isEnabled: true,
            spaceWarpField: .strength
        )
        let frequency = MusicReactiveMapping(
            target: .spaceWarp0,
            source: .treble,
            amount: 2,
            isEnabled: true,
            spaceWarpField: .param1
        )
        let duplicateFrequency = MusicReactiveMapping(
            target: .spaceWarp0,
            source: .mid,
            amount: 3,
            isEnabled: true,
            spaceWarpField: .param1
        )

        settings.musicReactiveMappings = [strength, frequency, duplicateFrequency]

        let mappings = settings.musicReactiveMappings
        #expect(mappings.count == 2)
        #expect(mappings.map(\.identityKey) == [strength.identityKey, frequency.identityKey])
        #expect(mappings.map(\.source) == [.bass, .treble])
    }

    @Test("Non-transform field values do not create duplicate mappings")
    func nonTransformMappingIdentityIgnoresSpaceWarpField() {
        let defaultKey = MusicReactiveMappingKey(target: .glow)
        let incidentalFieldKey = MusicReactiveMappingKey(target: .glow, spaceWarpField: .param1)
        #expect(defaultKey == incidentalFieldKey)
    }

    @Test("musicFields exposes exactly the fields each transform actually has")
    func musicFieldsMatchTransform() {
        #expect(SpaceWarpKind.mirror.musicFields == [.strength, .axisX, .axisY, .axisZ]) // per-axis fold share
        #expect(SpaceWarpKind.mengerFold.musicFields == [.strength])                   // no params, no axis
        #expect(SpaceWarpKind.sphereFold.musicFields == [.strength, .param1, .param2]) // two slots, no axis
        #expect(!SpaceWarpKind.twist.musicFields.contains(.param2)) // discrete handedness
        #expect(SpaceWarpKind.coxeter.musicFields == [.strength, .param1, .param2, .axisY, .axisZ])
        #expect(SpaceWarpKind.coxeter.musicFieldLabel(.axisY) == "Size")
        #expect(SpaceWarpKind.coxeter.musicFieldLabel(.axisZ) == "Source Angle")
        #expect(SpaceWarpKind.coxeter.range(for: .axisZ) == (-Float.pi...Float.pi))
        #expect(SpaceWarpKind.vortex.musicFields == [.strength, .param1, .axisX, .axisY, .axisZ])
        #expect(SpaceWarpKind.pinchBulge.musicFieldLabel(.axisZ) == "Centre Z")
        #expect(SpaceWarpKind.spiralRepeat.musicFields == [.strength, .param1, .param2, .axisX, .axisY, .axisZ])
        #expect(SpaceWarpKind.juliaStep.musicFields == [.strength, .param1, .param2])
        #expect(SpaceWarpKind.helicalRepeat.musicFieldLabel(.param2) == "Orbit Radius")

        // The UI projects this descriptor list directly, so field labels/ranges
        // cannot drift from a transform's authored WarpDescriptor.
        let rippleFields = SpaceWarpKind.ripple.musicFieldDescriptors
        #expect(rippleFields.map(\.field) == [.strength, .param1, .param2, .axisX, .axisY, .axisZ])
        #expect(rippleFields.first(where: { $0.field == .param1 })?.label == "Frequency")
        #expect(rippleFields.first(where: { $0.field == .param1 })?.range == 0.1...8.0)
        #expect(rippleFields.first(where: { $0.field == .param2 })?.range == -180...180)
    }
}

@Suite("FC_HAS_SPACEWARP pipeline-key gate")
struct SpaceWarpPipelineKeyTests {

    // The renderer bakes FC_HAS_SPACEWARP into a distinct pipeline variant and folds
    // its state into the cache key as `_SW0/_SW1`. `FractalPreset.pipelineCacheKey`
    // must carry the SAME segment (in the `_B..._SW..._N` scene slot) or a
    // prewarmed/preset pipeline is stored under a key `selectPipeline` never looks up.
    // These lock the key ⇄ FC pairing so a warped scene can never collide with the
    // `_SW0` (seam-compiled-out) variant.

    private func preset(_ configure: (RenderSettings) -> Void) -> FractalPreset {
        let s = RenderSettings()
        s.fractalType = .mandelbox
        configure(s)
        return FractalPreset.fromSettings(s, name: "k")
    }

    @Test("Empty stack bakes _SW0; any transform bakes _SW1; keys are distinct")
    func keyReflectsSpaceWarpPresence() {
        let noWarp = preset { $0.spaceWarpStack = [] }
        #expect(noWarp.pipelineCacheKey.contains("_SW0"))
        #expect(!noWarp.pipelineCacheKey.contains("_SW1"))

        let warped = preset { $0.spaceWarpStack = [SpaceWarpOpValue(kind: .mirror)] }
        #expect(warped.pipelineCacheKey.contains("_SW1"))

        // Distinct keys ⇒ distinct pipeline variants ⇒ no collision.
        #expect(noWarp.pipelineCacheKey != warped.pipelineCacheKey)
    }

    @Test("The _SW segment sits in the scene slot, matching RenderPipelineKeyContext")
    func keySegmentPosition() {
        // RenderPipelineKeyContext builds `..._FI{n}{sceneKey}_N{neon}...` with
        // sceneKey = "_B{bubble}_SW{sw}{deTail}"; the preset key must mirror it
        // exactly. macOS presets prewarm the DE-tail-OFF variant, appending
        // "_HF0" after _SW; other platforms leave the de-tail segment empty.
        let warped = preset { $0.spaceWarpStack = [SpaceWarpOpValue(kind: .boxFold)] }
        #if os(macOS)
        #expect(warped.pipelineCacheKey.contains("_SW1_HF0_N"),
                "expected `_SW1_HF0` immediately before `_N` (the scene-segment slot): \(warped.pipelineCacheKey)")
        #else
        #expect(warped.pipelineCacheKey.contains("_SW1_N"),
                "expected `_SW1` immediately before `_N` (the scene-segment slot): \(warped.pipelineCacheKey)")
        #endif
    }

    @Test("Custom fractals conservatively keep the seam ON (_SW1)")
    func customKeepsSeamOn() {
        let custom = preset { $0.fractalType = .custom; $0.spaceWarpStack = [] }
        #expect(custom.pipelineCacheKey.contains("_SW1"))
    }
}
