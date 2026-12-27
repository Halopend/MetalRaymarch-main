//
//  ParameterRangeOverrides.swift
//  Threshold
//
//  User overrides of slider ranges, readable from any thread so the layers
//  that clamp parameter values can honour them.
//

import Foundation
import os

/// A user override of one or both ends of a slider's range. A `nil` side keeps
/// the slider's built-in bound.
struct ParameterRangeOverride: Codable, Equatable, Sendable {
    var lower: Double?
    var upper: Double?

    var isEmpty: Bool { lower == nil && upper == nil }

    /// The range the slider travels. Falls back to `base` if the override is
    /// not a valid range against it.
    func applied(to base: ClosedRange<Double>) -> ClosedRange<Double> {
        let lo = lower ?? base.lowerBound
        let hi = upper ?? base.upperBound
        guard lo.isFinite, hi.isFinite, lo < hi else { return base }
        return lo...hi
    }
}

/// Lock-backed copy of the overrides for code that clamps values off the main
/// actor (the parameter pipeline). Loaded from disk on first use so a value
/// saved beyond a built-in range survives before any slider has appeared.
enum ParameterRangeOverrides {
    static let defaultsKey = "ParameterSlider.rangeOverrides"

    private static let snapshot = OSAllocatedUnfairLock(
        initialState: load(from: .standard)
    )

    /// Set once the overrides saved before slider zoom existed have been cleared.
    static let zoomMigrationKey = "ParameterSlider.rangeOverridesClearedForZoom"

    static func load(from defaults: UserDefaults) -> [String: ParameterRangeOverride] {
        // One time: overrides widened sliders before they could zoom out.
        // Every slider goes back to its built-in range; values already beyond
        // it are kept, since only safety-limited controls clamp them now.
        if defaults === UserDefaults.standard, !defaults.bool(forKey: zoomMigrationKey) {
            defaults.removeObject(forKey: defaultsKey)
            defaults.set(true, forKey: zoomMigrationKey)
            return [:]
        }
        guard let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([String: ParameterRangeOverride].self, from: data)
        else { return [:] }
        return decoded.filter { !$0.value.isEmpty }
    }

    static func save(_ overrides: [String: ParameterRangeOverride], to defaults: UserDefaults) {
        if overrides.isEmpty {
            defaults.removeObject(forKey: defaultsKey)
        } else if let data = try? JSONEncoder().encode(overrides) {
            defaults.set(data, forKey: defaultsKey)
        }
    }

    static func publish(_ overrides: [String: ParameterRangeOverride]) {
        snapshot.withLock { $0 = overrides }
    }

    /// Cheap check so per-frame callers can skip building ids when nothing is overridden.
    static var hasOverrides: Bool { snapshot.withLock { !$0.isEmpty } }

    // MARK: Safety limits

    /// How far past its built-in range a control without a safety limit may
    /// go, by zooming its slider out or typing. A ceiling against runaway
    /// values, not a design range.
    static let extendedMagnitude: Double = 1_000_000

    /// Controls whose built-in range is a hard limit: GPU loop counts and
    /// budgets that can hang or exhaust the GPU, Vision Pro comfort limits,
    /// and timers that must stay positive. Their values never leave the
    /// built-in range, even with a saved override from an earlier version.
    /// The few in `raisableMaximums` can have their maximum raised on Mac.
    static let hardLimitedIDs: Set<String> = [
        ControlCatalog.colorMix.id,
        ControlCatalog.sphereProjectionBlend.id,
        ControlCatalog.gradientOffset.id,
        ControlCatalog.kaleidoscopeSegments.id,
        ControlCatalog.kaleidoscopeCentreX.id,
        ControlCatalog.kaleidoscopeCentreY.id,
        ControlCatalog.gradientSmoothing.id,
        ControlCatalog.lightVariationRate.id,
        ControlCatalog.pulseAmount.id,
        ControlCatalog.pulseSpeed.id,
        ControlCatalog.handPredictionOffset.id,
        ControlCatalog.handAttractionProjectionDistance.id,
        ControlCatalog.platformRadius.id,
        ControlCatalog.sphericalInversionRadius.id,
        ControlCatalog.sphereProjectionRadius.id,
        ControlCatalog.boundingShapeRadius.id,
        ControlCatalog.boundingShapeShadowDepth.id,
        ControlCatalog.boundSpaceWidth.id,
        ControlCatalog.boundSpaceDepth.id,
        ControlCatalog.boundSpaceHeight.id,
        ControlCatalog.boundAmbientStrength.id,
        ControlCatalog.iterations.id,
        ControlCatalog.colorIterations.id,
        ControlCatalog.maxRaySteps.id,
        ControlCatalog.overRelaxationMax.id,
        ControlCatalog.coneMarchStrength.id,
        ControlCatalog.hitDistance.id,
        ControlCatalog.resolutionScale.id,
        ControlCatalog.cellShadingLevels.id,
        ControlCatalog.edgeWindowRadius.id,
        ControlCatalog.edgeStrength.id,
        ControlCatalog.edgeThreshold.id,
        ControlCatalog.edgeSoftness.id,
        ControlCatalog.edgeSampleSpacing.id,
        ControlCatalog.edgeSmoothing.id,
        ControlCatalog.edgeAntiAliasing.id,
        ControlCatalog.linearRailMultiplier.id,
        ControlCatalog.safetyBubbleRadius.id,
        ControlCatalog.safetyBubbleMixedRadius.id,
        ControlCatalog.safetyBubbleBlend.id,
        ControlCatalog.colorSchemeAutoInterval.id,
        ControlCatalog.colorSchemeTransitionDuration.id,
    ]

    static func isHardLimited(_ id: String?) -> Bool {
        guard let id else { return false }
        return hardLimitedIDs.contains(id)
    }

    /// How high a Mac user may raise the maximum of a hard-limited control.
    /// The ceiling is absolute: the first three are per-pixel GPU loop
    /// budgets, which can hang the GPU if they grow without bound.
    struct RaisableMaximum: Sendable {
        let ceiling: Double
        let isWholeNumber: Bool
    }

    private static let raisableMaximums: [String: RaisableMaximum] = [
        ControlCatalog.iterations.id: .init(ceiling: 64, isWholeNumber: true),
        ControlCatalog.colorIterations.id: .init(ceiling: 64, isWholeNumber: true),
        ControlCatalog.maxRaySteps.id: .init(ceiling: 800, isWholeNumber: true),
        ControlCatalog.boundingShapeRadius.id: .init(ceiling: 100, isWholeNumber: false),
    ]

    /// Nil where the built-in maximum is final. Always nil off the Mac: other
    /// devices keep the built-in limits, including for scenes made with more.
    static func raisableMaximum(for id: String?) -> RaisableMaximum? {
        #if os(macOS)
        guard let id else { return nil }
        return raisableMaximums[id]
        #else
        return nil
        #endif
    }

    /// `base` with its maximum raised by `override`, never lowered and never
    /// past the control's ceiling. The minimum stays built in.
    static func raisedRange(for id: String, default base: ClosedRange<Double>,
                            override: ParameterRangeOverride?) -> ClosedRange<Double> {
        guard let raisable = raisableMaximum(for: id),
              let upper = override?.upper, upper.isFinite else { return base }
        let whole = raisable.isWholeNumber ? upper.rounded(.down) : upper
        return base.lowerBound...max(base.upperBound, min(raisable.ceiling, whole))
    }

    /// Where a control without a safety limit may go: `extendedMagnitude`
    /// either side of zero, and always its whole built-in range.
    static func extendedRange(including base: ClosedRange<Double>) -> ClosedRange<Double> {
        min(-extendedMagnitude, base.lowerBound)...max(extendedMagnitude, base.upperBound)
    }

    /// A saved slider override cannot expand a hard cap, except where
    /// `raisableMaximum(for:)` allows it.
    static func clampRange(for id: String, default base: ClosedRange<Float>) -> ClosedRange<Float> {
        if isHardLimited(id) {
            guard raisableMaximum(for: id) != nil,
                  let override = snapshot.withLock({ $0[id] }) else { return base }
            let raised = raisedRange(for: id, default: Double(base.lowerBound)...Double(base.upperBound),
                                     override: override)
            return base.lowerBound...Float(raised.upperBound)
        }
        let wide = extendedRange(including: Double(base.lowerBound)...Double(base.upperBound))
        return Float(wide.lowerBound)...Float(wide.upperBound)
    }

    /// Formula parameters have no catalog entry. Whole-number steps mark
    /// counts (iterations, folds), which keep their range as a hard limit.
    static func clampRange(forFormula id: String, default base: ClosedRange<Float>,
                           step: Float) -> ClosedRange<Float> {
        if step >= 1, step == step.rounded() { return base }
        let wide = extendedRange(including: Double(base.lowerBound)...Double(base.upperBound))
        return Float(wide.lowerBound)...Float(wide.upperBound)
    }

    static func clampRange(_ base: ClosedRange<Float>,
                           widenedBy override: ParameterRangeOverride) -> ClosedRange<Float> {
        let effective = override.applied(to: Double(base.lowerBound)...Double(base.upperBound))
        let lower = min(base.lowerBound, Float(effective.lowerBound))
        let upper = max(base.upperBound, Float(effective.upperBound))
        guard lower.isFinite, upper.isFinite else { return base }
        return lower...upper
    }
}
