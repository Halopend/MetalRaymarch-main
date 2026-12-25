import SwiftUI

/// The level of shader work in progress. A scene draws as soon as its own
/// shader is ready; the later levels replace it with faster versions.
enum ShaderCompileStage: Equatable, Sendable {
    /// The renderer's general shader, once per launch.
    case preparing
    /// A custom formula, compiled into the scene's shader from source.
    case formula(name: String)
    case surface
    case atmosphere
    case filter
    /// The variant specialized for the scene's structure.
    case optimizing
    /// The variant with settled values compiled in as constants.
    case baking

    /// The level that compiling `config` counts as.
    static func effects(in config: SurfaceEffectConfig) -> Self {
        config.customEffect == nil && config.customAtmosphere != nil ? .atmosphere : .surface
    }

    var title: String {
        switch self {
        case .preparing: String(localized: "Preparing shaders…")
        case .formula(let name): String(localized: "Compiling custom shader “\(name)”…")
        case .surface: String(localized: "Compiling surface effect…")
        case .atmosphere: String(localized: "Compiling atmosphere…")
        case .filter: String(localized: "Compiling filter…")
        case .optimizing: String(localized: "Optimizing shader…")
        case .baking: String(localized: "Baking parameters…")
        }
    }

    var icon: String {
        switch self {
        case .preparing, .formula, .surface, .atmosphere, .filter: "hammer.fill"
        case .optimizing: "bolt.fill"
        case .baking: "oven.fill"
        }
    }
}

/// Compile progress in the corner of the viewport, with the FPS readout. It
/// does not depend on the controls panel, and takes input only on the button
/// that cancels a compile the picture does not depend on.
struct ShaderCompileStatusView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var stage: ShaderCompileStage?

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let stage { capsule(stage).transition(.opacity) }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: stage)
        .task { await follow() }
    }

    /// The build queue works outside observation, so poll it. A level has to
    /// be seen twice in a row, so work that finishes at once never flashes.
    private func follow() async {
        var last: ShaderCompileStage?
        while !Task.isCancelled {
            let current = appModel.shaderCompileStage
            if current == last, current != stage { stage = current }
            last = current
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    private func capsule(_ stage: ShaderCompileStage) -> some View {
        HStack(spacing: 7) {
            ProgressView()
                .controlSize(.mini)
                .tint(.white)
                .accessibilityHidden(true)
            Image(systemName: stage.icon)
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(stage.title)
                .lineLimit(1)
                .truncationMode(.middle)
            if appModel.canCancelShaderCompile {
                Button {
                    self.stage = nil
                    appModel.cancelShaderCompile()
                } label: {
                    Image(systemName: AppIcons.xmarkCircleFill)
                        .foregroundStyle(.white.opacity(0.7))
                        .padding(6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(-6)
                .help("Cancel compiling")
                .accessibilityLabel("Cancel compiling")
            }
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.black.opacity(0.84), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.white.opacity(0.2)))
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: 320, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}
