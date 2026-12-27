import Foundation

/// How the engine that is drawing gets its picture. That engine writes it each
/// frame, whichever of the two it is, and every indicator shows this one.
struct ShaderStatus: Equatable, Sendable {
    enum Level: Sendable {
        /// The scene's own shader is not ready. Something else stands in.
        case compiling
        /// The scene's own shader draws, and reads its values live.
        case ready
        /// The current values are compiled in.
        case baked
    }
    var level = Level.compiling
    /// While `compiling`, whether the shader is being built, not waiting after a
    /// failure. Otherwise whether a faster one is on its way.
    var isBuilding = false

    var title: LocalizedStringResource {
        switch level {
        case .compiling: "Compiling…"
        case .ready: "Ready"
        case .baked: "Baked"
        }
    }

    var help: LocalizedStringResource {
        switch level {
        case .compiling: "The scene's own shader is not ready yet, so something else stands in."
        case .ready: "The scene's own shader draws, and reads its values live."
        case .baked: "The current values are compiled into the shader."
        }
    }

    var icon: String {
        switch level {
        case .compiling: "hammer.fill"
        case .ready: "checkmark.circle.fill"
        case .baked: "oven.fill"
        }
    }
}
