import SwiftUI

extension View {
    /// The shared "module card" chrome: padded rounded rect tinted by an accent.
    /// This is the box wrapper that was copy-pasted ~15× across the control tabs
    /// (`.padding(10).background(RoundedRectangle(cornerRadius: 10).fill(...))`).
    func moduleCard(_ accent: Color, opacity: Double = 0.06) -> some View {
        self
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(accent.opacity(opacity)))
    }
}

/// One standard native slider presentation. The catalog owns the range,
/// observable value, and commit path; this value owns only presentation choices.
struct CatalogSliderRow: View, Identifiable {
    let spec: ControlSpec
    let cache: ControlStateStore
    var label: String? = nil
    var icon: String? = nil
    var enabled: Binding<Bool> = .constant(true)
    var showToggle = false
    var valueFormat: ((Float) -> String)? = nil
    var musicTargetID: String? = nil
    var pairedColor: Binding<SIMD3<Float>>? = nil
    /// Composite controls can keep their existing multi-field commit policy.
    var onChanged: (() -> Void)? = nil

    nonisolated var id: ControlID { spec.controlID }
    private var binding: UIBinding {
        guard let descriptor = ParameterCatalog.allByID[spec.id] else {
            preconditionFailure("Missing standard control: \(spec.id)")
        }
        return descriptor.ui
    }

    var body: some View {
        EffectSliderRow(
            icon: icon ?? spec.icon, label: label ?? spec.name,
            value: Binding(get: { binding.read(cache) }, set: { binding.stage(cache, $0) }),
            range: spec.range, enabled: enabled,
            onChanged: { if let onChanged { onChanged() } else { binding.commit(cache) } },
            showToggle: showToggle, valueFormat: valueFormat,
            musicTargetID: musicTargetID, pairedColor: pairedColor,
            rangeKey: spec.id,
            step: [ControlCatalog.colorIterations.id, ControlCatalog.cellShadingLevels.id,
                   ControlCatalog.linearRailMultiplier.id].contains(spec.id) ? 1 : nil
        )
    }
}

/// Standard control groups preserve the native row and divider geometry while
/// sharing rendering across screens. Stable control IDs retain interaction state.
struct CatalogSliderGroup: View {
    let rows: [CatalogSliderRow]
    var spacing: CGFloat = 4
    var dividers = true

    var body: some View {
        VStack(spacing: spacing) {
            ForEach(rows) { row in
                if dividers, row.id != rows.first?.id {
                    Divider().padding(.leading, 159)
                }
                row
            }
        }
    }
}
