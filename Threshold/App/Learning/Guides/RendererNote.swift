import SwiftUI

/// Connects an entry to what the renderer does with it. An entry about pure
/// geometry has no note.
struct RendererNote: View {
    let topic: SymmetryTopic

    var body: some View {
        if let text = Self.text(topic) {
            VStack(alignment: .leading, spacing: 6) {
                Label {
                    Text("In the renderer", tableName: "Learning")
                } icon: {
                    Image(systemName: "cpu")
                }
                .font(.subheadline.weight(.semibold))
                text
                if Self.usesCoxeterFold(topic) {
                    ScenesUsingTransform(kind: .coxeter)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            .accessibilityElement(children: .combine)
        }
    }

    static func usesCoxeterFold(_ topic: SymmetryTopic) -> Bool {
        topic == .chambers || topic == .tilings || topic == .coxeter
    }

    static func text(_ topic: SymmetryTopic) -> Text? {
        switch topic {
        case .julia:
            Text("Julia Step squares the XY coordinates as a complex number and adds c. It leaves depth unchanged. The scene uses up to 16 steps. The 96-step map is for closer inspection.", tableName: "Learning")
        case .menger:
            Text("This model uses the classical cube construction. In a scene, the Menger formula folds space to estimate distance. Changing the scale, offsets or rotation can change the pattern of openings.", tableName: "Learning")
        case .marching:
            Text("Threshold samples a fractal distance estimate along each ray. A smaller hit threshold asks the ray to get closer, which can take more steps.", tableName: "Learning")
        case .lipschitz:
            Text("The Scale transform multiplies sample coordinates by s. Threshold divides the distance estimate by |s|, with a minimum divisor of 0.001 near zero. A mirror fold alone needs no correction.", tableName: "Learning")
        case .normals:
            Text("Threshold can estimate a normal by comparing distance samples around a hit. The direction of steepest increase points out of the surface and sets the angle used for shading.", tableName: "Learning")
        case .symmetry:
            Text("A fold transform uses a symmetry in reverse. It sends every point to one representative position, so the fractal is measured once and appears everywhere the symmetry reaches.", tableName: "Learning")
        case .angles:
            Text("The numbers on a Coxeter transform are these divisions. Order n places two of its mirrors π ÷ n apart.", tableName: "Learning")
        case .chambers:
            Text("The Coxeter transform reflects each sample point across the mirrors until no mirror is behind it. The point is then in one chamber, and the fractal is measured there. One measurement fills every chamber.", tableName: "Learning")
        case .tilings:
            Text("On a sphere or a plane the fold only reflects, so distances stay the same. In the hyperbolic disk the third mirror is a sphere. Folding across it changes lengths, and the renderer rescales the distance estimate to match.", tableName: "Learning")
        case .coxeter:
            Text("This fold runs on every distance sample, before the formula. A ray takes many samples, so each added mirror pass costs time across the whole image.", tableName: "Learning")
        case .conway, .building, .simplexes, .notation, .duals, .cross, .cells, .cellChambers:
            nil
        }
    }
}

/// Names only. The reader never loads a scene.
struct ScenesUsingTransform: View {
    let kind: SpaceWarpKind
    @Environment(AppModel.self) private var appModel: AppModel?
    @State private var names: [String] = []

    var body: some View {
        // Scan the library once, not on every redraw of a card being edited.
        ZStack(alignment: .leading) {
            if !names.isEmpty {
                Text("Scenes that use it: \(names.formatted(.list(type: .and)))", tableName: "Learning")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: kind) {
            names = SceneContentsSummary.sceneNames(
                using: kind, in: appModel?.presetManager.sceneCatalogPresets ?? [])
        }
    }
}
