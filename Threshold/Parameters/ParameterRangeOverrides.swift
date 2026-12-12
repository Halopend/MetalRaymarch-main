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

    static func load(from defaults: UserDefaults) -> [String: ParameterRangeOverride] {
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

    /// The range value layers should clamp to for `id`. Never narrower than
    /// `base`: narrowing a slider gives it finer travel, it does not stop
    /// gestures, music or saved scenes from using the built-in range.
    static func clampRange(for id: String, default base: ClosedRange<Float>) -> ClosedRange<Float> {
        guard let override = snapshot.withLock({ $0.isEmpty ? nil : $0[id] }) else { return base }
        return clampRange(base, widenedBy: override)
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
