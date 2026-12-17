//
//  EffectsTabView.swift
//  Threshold
//
//  Shared controls for the Effects tab.
//

import SwiftUI

/// Compact color well embedded beside an effect's name by `EffectSliderRow`.
///
/// Keeping the color inside the effect row makes “amount + color” a reusable
/// visual pattern for fog, glow, bloom, and future tinted effects.
struct EffectColorWell: View {
    let effectName: String
    @Binding var color: SIMD3<Float>
    let onChanged: () -> Void

    var body: some View {
        PopoverColorPicker(title: String(localized: "\(effectName) color"), color: $color, onChanged: onChanged)
    }
}
