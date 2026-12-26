// A development window onto the verified engine: swift run -c release engine-viewer
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import VerifiedEngine

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Started from a package there is no bundle, so ask to be an ordinary app with a window.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        // `--snapshot file.png`: save the window once it has settled, then quit. For checks.
        let arguments = CommandLine.arguments
        if let i = arguments.firstIndex(of: "--snapshot"), i + 1 < arguments.count {
            Task {
                try? await Task.sleep(for: .seconds(3))
                if let view = NSApp.windows.first(where: { $0.contentView != nil && $0.isVisible })?.contentView, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: image)
                    try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: arguments[i + 1]))
                }
                NSApp.terminate(nil)
            }
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct ViewerApp: SwiftUI.App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = ViewerModel()

    var body: some SwiftUI.Scene {
        WindowGroup("Verified Engine") {
            HStack(spacing: 0) {
                EngineView(model: model).frame(minWidth: 480, minHeight: 360).overlay(alignment: .topLeading) { Readout(model: model) }
                Controls(model: model).frame(width: 300)
            }
        }
        .defaultSize(width: 1280, height: 760)
    }
}

struct Readout: View {
    let model: ViewerModel
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let message = model.message { Text(message).foregroundStyle(.red) }
            Text(String(format: "%.1f ms on the GPU", model.milliseconds)).font(.title3.monospacedDigit().bold())
            Text(verbatim: "\(model.size.x) × \(model.size.y)")
            Text(String(format: "Compiled %d times, last %.2f s", model.compiles, model.compileSeconds))
        }
        .font(.caption.monospacedDigit()).padding(8).background(.regularMaterial, in: .rect(cornerRadius: 8)).padding(10).allowsHitTesting(false)
    }
}

struct Controls: View {
    @Bindable var model: ViewerModel

    var body: some View {
        Form {
            Section { Picker("Scene", selection: $model.stage) { ForEach(ViewerModel.Stage.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).labelsHidden() }
            Section("Engine") {
                Toggle("Solve repeats", isOn: $model.solves)
                Toggle("Exact edges", isOn: $model.isExact).help("Solves every repeat that can be. Sharper outlines, slower.")
                Toggle("Share rays", isOn: $model.sharesRays)
                Toggle("Share shadow rays", isOn: $model.sharesShadows)
                Picker("Resolution", selection: $model.resolution) { Text("Full").tag(1.0); Text("Half").tag(0.5) }
                Toggle("Turn slowly", isOn: $model.turns)
                Toggle("Lock the shape", isOn: $model.locks).help("Compiles its values in, so it draws faster. While locked, every change of the shape compiles.")
                Button("Reset Camera") { model.resetCamera() }
            }
            switch model.stage {
            case .overview: overview
            case .polytopes: PolytopeControls(model: model)
            case .formulas: FormulaControls(model: model)
            case .scenes: SceneControls(model: model)
            }
            Section("Light") {
                Dial("Direction", $model.lightAngle, -180...180)
                Dial("Height", $model.lightHeight, 5...90)
                Dial("Ambient", $model.ambient, 0...1)
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var overview: some View {
            Section("3D repeat") {
                Toggle("Show", isOn: $model.showsCube)
                ShapePicker(shape: $model.cubeShape, dimension: 3)
                Dial("Levels", $model.cubeLevels, 0...7, step: 1)
                Dial("Size of copies", $model.cubeRatio, 0.2...0.55)
                Dial("Distance", $model.cubeSite, 0.6...1.8)
                ColorPicker("Colour", selection: $model.cubeColor, supportsOpacity: false)
                LevelColors(looks: $model.cubeLooks, base: model.cubeColor, levels: Int(model.cubeLevels), model: model)
            }
            Section("Slice of a higher dimension") {
                Toggle("Show", isOn: $model.showsSlice)
                ShapePicker(shape: $model.sliceShape, dimension: model.sliceDimension)
                Picker("Dimension", selection: $model.sliceDimension) { ForEach(3...5, id: \.self) { Text(verbatim: "\($0)D").tag($0) } }.pickerStyle(.segmented)
                Dial("Levels", $model.sliceLevels, 0...7, step: 1)
                Dial("Size of copies", $model.sliceRatio, 0.2...0.55)
                Dial("Slice position", $model.sliceOffset, -1...1)
                Dial("Slice turn", $model.sliceTurn, 0...1.57)
                ColorPicker("Colour", selection: $model.sliceColor, supportsOpacity: false)
                LevelColors(looks: $model.sliceLooks, base: model.sliceColor, levels: Int(model.sliceLevels), model: model)
            }
            Section("Solid") {
                Picker("Shape", selection: $model.solid) {
                    Text("None").tag(RegularSolid?.none)
                    ForEach(RegularSolid.allCases, id: \.self) { Text($0.title).tag(RegularSolid?.some($0)) }
                }
                if model.solid?.dimension == 4 {
                    Dial("Slice position", $model.solidOffset, -1.2...1.2)
                    Dial("Slice turn", $model.solidTurn, 0...1.57)
                }
                ColorPicker("Colour", selection: $model.solidColor, supportsOpacity: false)
            }
            Section("Mandelbox") {
                Toggle("Show", isOn: $model.showsBox)
                Dial("Scale", $model.boxScale, 1.7...3.2)
                Dial("Inner radius²", $model.boxInner, 0.02...0.9)
                Dial("Iterations", $model.boxIterations, 1...16, step: 1)
                ColorPicker("Colour", selection: $model.boxColor, supportsOpacity: false)
            }
    }
}

struct PolytopeControls: View {
    @Bindable var model: ViewerModel

    var body: some View {
        Section("Shape in the middle") {
            Picker("Dimension", selection: $model.polyDimension) { Text(verbatim: "3D").tag(3); Text(verbatim: "4D").tag(4) }.pickerStyle(.segmented)
            LevelShapePicker(shape: $model.polyShape, group: model.levels.first?.group ?? .cube)
            Stepper("Levels: \(model.levels.count)", value: Binding { model.levels.count } set: { n in
                if n < model.levels.count { model.levels.removeLast() } else if let last = model.levels.last { model.levels.append(last) }
            }, in: 1...5)
            if model.polyDimension == 4 {
                Dial("Slice position", $model.polyOffset, -1...1)
                Dial("Slice turn", $model.polyTurn, 0...1.57)
            }
            ColorPicker("Colour", selection: $model.polyColor, supportsOpacity: false)
            LevelColors(looks: $model.polyLooks, base: model.polyColor, levels: model.levels.count, model: model)
        }
        ForEach(model.levels.indices, id: \.self) { k in
            Section("Level \(k + 1)") {
                Picker("Arranged as", selection: $model.levels[k].group) { ForEach(MirrorGroup.all(in: model.polyDimension), id: \.self) { Text($0.title).tag($0) } }
                Picker("Copies", selection: $model.levels[k].corner) { ForEach(0..<model.polyDimension, id: \.self) { Text(verbatim: "\(model.levels[k].group.count(corner: $0))").tag($0) } }
                LevelRow("Colour", $model.polyLooks, k + 1, model.polyColor, model)
                // The copies' own faces come from the level that sits on them, or this one when it is the last.
                LevelShapePicker(shape: $model.levels[k].shape, group: model.levels[min(k + 1, model.levels.count - 1)].group)
                Dial("Size", value($model.levels[k].ratio), 0.15...0.6)
                Dial("Distance", value($model.levels[k].distance), 0.5...1.8)
                Dial("Turn (degrees)", Binding { Double(model.levels[k].turn) * 180 / .pi } set: { model.levels[k].turn = Float($0 * .pi / 180) }, 0...180)
            }
        }
    }
    private func value(_ b: Binding<Float>) -> Binding<Double> { Binding { Double(b.wrappedValue) } set: { b.wrappedValue = Float($0) } }
}

struct FormulaControls: View {
    @Bindable var model: ViewerModel
    @State private var isOpening = false

    var body: some View {
        Section("Formula") {
            Picker("File", selection: $model.fileID) { ForEach(model.files) { Text($0.name).tag($0.id) } }
            Button("Open a .threshfx File…") { isOpening = true }
                .fileImporter(isPresented: $isOpening, allowedContentTypes: [UTType(filenameExtension: "threshfx") ?? .json, .json]) { if case .success(let url) = $0 { model.open(url) } }
            if let problem = model.fileProblem { Text(problem).font(.callout).foregroundStyle(.red) }
            ForEach(model.file?.notes ?? [], id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.secondary) }
            Dial("Iterations", $model.formulaIterations, 1...30, step: 1)
            Dial("Cut to radius", $model.formulaRadius, 0.3...4)
            Dial("Step length", $model.formulaStep, 0.2...1)
            ColorPicker("Colour", selection: $model.formulaColor, supportsOpacity: false)
        }
        if let file = model.file {
            Section(file.name) {
                ForEach(file.parameters) { p in
                    let value = Binding { model.formulaValues[p.index] ?? p.initial } set: { model.formulaValues[p.index] = $0 }
                    if p.isSwitch { Toggle(p.name, isOn: Binding { value.wrappedValue >= 0.5 } set: { value.wrappedValue = $0 ? 1 : 0 }) }
                    else if !p.choices.isEmpty { Picker(p.name, selection: value) { ForEach(p.choices, id: \.value) { Text($0.name).tag($0.value) } } }
                    else { Dial(p.name, Binding { Double(value.wrappedValue) } set: { value.wrappedValue = Float($0) }, Double(p.range.lowerBound)...Double(p.range.upperBound)) }
                }
                Button("Use the File's Values") { model.useDefaults() }
            }
        }
    }
}

struct SceneControls: View {
    @Bindable var model: ViewerModel
    @State private var isOpening = false

    var body: some View {
        Section("Scene from the app") {
            Picker("Scene", selection: $model.sceneName) { ForEach(model.sceneFiles, id: \.name) { Text($0.name).tag($0.name) } }
            Button("Open a .thresh Scene…") { isOpening = true }
                .fileImporter(isPresented: $isOpening, allowedContentTypes: ["thresh", "threshx"].compactMap { UTType(filenameExtension: $0) }) { if case .success(let url) = $0 { model.openScene(url) } }
            if let problem = model.sceneProblem { Text(problem).font(.callout).foregroundStyle(.red) }
            if let missing = model.sceneFile?.missing, !missing.isEmpty {
                Label("Not drawn yet: \(missing.formatted()). The shape will differ from the app.", systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.secondary)
            }
            if model.sceneFile?.scene.palette != nil { Toggle("The scene's own colours", isOn: $model.paints) }
            if model.sceneFile?.scene.clearing != nil { Toggle("Safety bubble", isOn: $model.clears) }
            Text("Drag to look around, scroll to move. Lights that follow music stand still, and glow is not drawn.").font(.callout).foregroundStyle(.secondary)
        }
        if let file = model.sceneFile, file.scene.palette == nil || !model.paints {
            Section("Colours") { LevelColors(looks: $model.sceneLooks, base: ViewerModel.sceneColor, levels: model.sceneLevels, model: model, isOpen: true) }
        }
        if let transforms = model.sceneFile?.scene.nodes.first?.transforms, !transforms.isEmpty {
            Section("Space transforms") {
                ForEach(transforms.indices, id: \.self) { k in
                    Toggle(transforms[k].map.title, isOn: Binding { !model.offTransforms.contains(k) } set: { if $0 { model.offTransforms.remove(k) } else { model.offTransforms.insert(k) } })
                    if transforms[k].map.hasAmount, !model.offTransforms.contains(k) {
                        Dial("Amount", Binding { Double(min(model.transformAmounts[k] ?? transforms[k].amount, 1)) } set: { model.transformAmounts[k] = Float($0) }, 0...1)
                    }
                }
            }
        }
    }
}

private extension SpaceMap {
    var title: String {
        switch self {
        case .inversion: "Sphere Inversion"
        case .sphereFold: "Sphere Fold"
        case .boxFold(_, let repeats): repeats ? "Hall of Mirrors" : "Box Fold"
        case .mengerFold: "Menger Fold"
        case .offsetFold: "Offset Fold"
        case .kaleidoscope: "Kaleidoscope"
        case .shells: "Shells"
        case .scaleRepeat: "Scale Repeat"
        case .spiralRepeat: "Spiral Repeat"
        case .mirrors(let p, let q, _): "Mirrors {\(p), \(q)}"
        case .honeycomb(let p, let q, let r, _, _): "Honeycomb {\(p), \(q), \(r)}"
        case .tiling: "Tiling"
        case .scale: "Scale"
        case .similarity: "Move and Scale"
        case .planeFold: "Plane Fold"
        case .mandelboxStep: "Mandelbox Step"
        }
    }
    var hasAmount: Bool { switch self { case .scale, .similarity, .spiralRepeat, .mandelboxStep: false; default: true } }
}

/// One level's colour, and the colour it pulses to.
struct LevelRow: View {
    let title: String, level: Int, base: Color, model: ViewerModel
    @Binding var looks: [Int: LevelLook]
    init(_ title: String, _ looks: Binding<[Int: LevelLook]>, _ level: Int, _ base: Color, _ model: ViewerModel) { self.title = title; self.level = level; self.base = base; self.model = model; _looks = looks }
    private var look: Binding<LevelLook> { Binding { looks[level] ?? LevelLook() } set: { looks[level] = $0 == LevelLook() ? nil : $0 } }

    var body: some View {
        HStack {
            Text(title); Spacer()
            if look.wrappedValue.color != nil { Button("Reset", systemImage: "arrow.uturn.backward") { look.wrappedValue.color = nil }.labelStyle(.iconOnly).buttonStyle(.borderless).help("Use the shape's colour") }
            ColorPicker(title, selection: Binding { look.wrappedValue.color ?? base } set: { look.wrappedValue.color = $0 }, supportsOpacity: false).labelsHidden()
            Toggle("Pulse", isOn: Binding { look.wrappedValue.pulse != nil } set: { look.wrappedValue.pulse = $0 ? .white : nil }).toggleStyle(.button).accessibilityLabel("Pulse \(title)")
        }
        if let pulse = look.wrappedValue.pulse {
            ColorPicker("Pulses to", selection: Binding { pulse } set: { look.wrappedValue.pulse = $0 }, supportsOpacity: false)
            // Slow enough never to flash.
            Dial("Pulses a second", Binding { look.wrappedValue.speed } set: { new in
                look.wrappedValue.shift += model.time * (look.wrappedValue.speed - new); look.wrappedValue.speed = new
            }, 0.05...2)
            Dial("Start", look.offset, 0...1)
        }
    }
}

/// Every level's colour in one list. One left alone follows the shape's own colour.
struct LevelColors: View {
    @Binding var looks: [Int: LevelLook]
    let base: Color, levels: Int, model: ViewerModel
    @State var isOpen = false
    var body: some View {
        DisclosureGroup("Colour each level", isExpanded: $isOpen) {
            HStack {
                Button("Pulse Every Level") { model.pulseEvery(&looks, levels) }
                if looks.values.contains(where: { $0.pulse != nil }) { Button("Stop") { for k in looks.keys { looks[k]?.pulse = nil } } }
            }
            ForEach(0...levels, id: \.self) { k in LevelRow(k == 0 ? "Middle" : "Level \(k)", $looks, k, base, model) }
        }
    }
}

struct LevelShapePicker: View {
    @Binding var shape: PolytopeRepeat.Shape
    let group: MirrorGroup
    var body: some View {
        Picker("Shape", selection: $shape) {
            Text("Not drawn").tag(PolytopeRepeat.Shape.none)
            Text("Ball").tag(PolytopeRepeat.Shape.ball)
            ForEach(0..<group.dimension, id: \.self) { Text("\(group.count(corner: $0)) faces").tag(PolytopeRepeat.Shape.solid(corner: $0)) }
        }
    }
}

private extension MirrorGroup {
    var title: String {
        switch self {
        case .tetrahedron: "Tetrahedron"
        case .cube: "Cube"
        case .icosahedron: "Icosahedron"
        case .tesseract: "Tesseract"
        case .demitesseract: "Demitesseract"
        case .cell24: "24-cell"
        case .cell120: "120-cell"
        }
    }
}

struct Dial: View {
    let title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double?
    init(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, step: Double? = nil) { self.title = title; self.value = value; self.range = range; self.step = step }
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack { Text(title); Spacer(); Text(String(format: step == nil ? "%.2f" : "%.0f", value.wrappedValue)).monospacedDigit().foregroundStyle(.secondary) }
            Group {
                if let step { Slider(value: value, in: range, step: step) } else { Slider(value: value, in: range) }
            }.labelsHidden().accessibilityLabel(title)
        }
    }
}

struct ShapePicker: View {
    @Binding var shape: RepeatShape
    let dimension: Int
    var body: some View {
        Picker("Shape", selection: $shape) { ForEach(RepeatShape.allCases, id: \.self) { Text($0.title(dimension)).tag($0) } }
    }
}

private extension RepeatShape {
    func title(_ n: Int) -> String {
        switch self {
        case .ball: "Ball"
        case .cube: ["Cube", "Tesseract", "5-cube"][n - 3]
        case .octahedron: ["Octahedron", "16-cell", "5D cross"][n - 3]
        case .rhombic: ["Rhombic dodecahedron", "24-cell", "5D rhombic"][n - 3]
        }
    }
}
private extension RegularSolid {
    var title: String {
        switch self {
        case .cell5: "5-cell (4D)"
        case .cell8: "Tesseract (4D)"
        case .cell16: "16-cell (4D)"
        case .cell24: "24-cell (4D)"
        case .cell120: "120-cell (4D)"
        default: rawValue.capitalized
        }
    }
}
