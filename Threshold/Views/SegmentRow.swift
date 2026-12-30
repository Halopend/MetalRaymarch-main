#if os(macOS)
import SwiftUI

/// A labelled row of segments drawn by SwiftUI, for rows in a lazy list.
///
/// The system's segmented picker is an AppKit control. While a lazy list
/// prepared a row that was off screen, SwiftUI set the control's selection
/// before it had any segments, and AppKit stopped the app with "index (1)
/// beyond bounds (0)". It is also slow to create for each row that scrolls in.
struct SegmentRow<Value: Hashable>: View {
    let title: LocalizedStringKey
    let options: [Value]
    @Binding var selection: Value
    let name: (Value) -> String

    var body: some View {
        HStack(spacing: 8) {
            Text(title).fixedSize()
            HStack(spacing: 0) {
                ForEach(options, id: \.self) { option in
                    segment(option)
                }
            }
            .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.5)))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(title))
    }

    private func segment(_ option: Value) -> some View {
        let isSelected = option == selection
        return Button { selection = option } label: {
            Text(name(option))
                .lineLimit(1)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 24)
                .background(RoundedRectangle(cornerRadius: 6).fill(.tertiary).opacity(isSelected ? 1 : 0))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
#endif
