import Foundation

/// What Bake Parameters did for the last drawn frame. The renderer writes it
/// and the Acceleration page shows it, so a baked scene, one waiting for a
/// value to settle and one drawing from an earlier bake can be told apart.
enum ShaderBakeState: UInt8, Sendable {
    case off
    /// A value changed recently. The frame reads live values.
    case settling
    /// The values have settled and their shader is being built.
    case compiling
    /// An earlier baked shader whose values all still match draws the frame.
    case standIn
    case baked
    case interactive, balanced

    /// A catalog key, so the status reads in the reader's language.
    var title: LocalizedStringResource {
        switch self {
        case .off: "Off"
        case .settling: "Waiting for values to settle"
        case .compiling: "Compiling"
        case .standIn: "Using an earlier bake"
        case .baked: "Baked"
        case .interactive: "Interactive"
        case .balanced: "Balanced"
        }
    }

    var icon: String {
        switch self {
        case .off: "circle"
        case .settling: "hourglass"
        case .compiling: "oven.fill"
        case .standIn: "clock.arrow.circlepath"
        case .baked: "checkmark.circle.fill"
        case .interactive: "hand.draw"
        case .balanced: "circle.lefthalf.filled"
        }
    }
}
