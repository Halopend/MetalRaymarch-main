import SwiftUI
import VerifiedEngine

/// The app's way of setting up a repeat, turned into the engine's: one recipe for every level, and what single levels
/// do differently. Only the viewer knows it.
struct RepeatRecipe: Equatable {
    enum Polytope: String, CaseIterable {
        case tetrahedron = "Tetrahedron", cube = "Cube", octahedron = "Octahedron", dodecahedron = "Dodecahedron", icosahedron = "Icosahedron"
        case tesseract = "Tesseract", cell16 = "16-cell", demitesseract = "Demitesseract", cell24 = "24-cell", cell120 = "120-cell", cell600 = "600-cell"

        /// Its mirrors, and which corner of their chamber is a corner, an edge, a face and a cell of the polytope.
        /// Two polytopes with the same mirrors have them in opposite order.
        var mirrors: (group: MirrorGroup, places: [Int]) {
            switch self {
            case .tetrahedron: (.tetrahedron, [0, 1, 2])
            case .cube: (.cube, [0, 1, 2])
            case .octahedron: (.cube, [2, 1, 0])
            case .icosahedron: (.icosahedron, [0, 1, 2])
            case .dodecahedron: (.icosahedron, [2, 1, 0])
            case .tesseract: (.tesseract, [0, 1, 2, 3])
            case .cell16: (.tesseract, [3, 2, 1, 0])
            case .demitesseract: (.demitesseract, [0, 1, 2, 3])
            case .cell24: (.cell24, [2, 0, 1, 3])
            case .cell120: (.cell120, [2, 0, 1, 3])
            case .cell600: (.cell120, [3, 1, 0, 2])
            }
        }
        static func all(in dimension: Int) -> [Polytope] { allCases.filter { $0.mirrors.group.dimension == dimension } }
        func title(of position: Int) -> String {
            let count = mirrors.group.count(corner: mirrors.places[position])
            return self == .demitesseract ? "\(count) places" : "\(count) \(["corners", "edges", "faces", "cells"][position])"
        }
    }
    enum Mode: String, CaseIterable { case draw = "Draw", hide = "Hide", skip = "Skip" }
    /// What a level does differently. nil takes the recipe's value.
    struct Rule: Equatable {
        var mode = Mode.draw
        var polytope: Polytope?, position: Int?, shape: PolytopeRepeat.Shape?, size: Double?, gap: Double?, turn: Double?, tilt: Double?
    }

    var shape = PolytopeRepeat.Shape.ball, polytope = Polytope.cube
    /// 0 for corners, then edges, faces and, in 4D, cells.
    var position = 2
    var size = 0.45
    /// 0 touches, below 0 overlaps. A share of the touching distance.
    var gap = 0.0
    /// In degrees.
    var turn = 0.0, tilt = 0.0
    var levels = 5, showFrom = 0
    /// By level, 0 for the shape in the middle, where only `mode` counts.
    var rules: [Int: Rule] = [:]

    func polytope(_ k: Int) -> Polytope { rules[k]?.polytope ?? polytope }
    func position(_ k: Int) -> Int { rules[k]?.position ?? position }
    /// The levels that are there: a skipped one is left out, and later ones grow on the one before it.
    var present: [Int] { (0...levels).filter { $0 == 0 || rules[$0]?.mode != .skip } }
    /// A shape's faces come from the polytope of the copies that sit on it. The last level has only its own.
    func faces(_ k: Int) -> MirrorGroup { polytope(present.first { $0 > k } ?? max(k, 1)).mirrors.group }
    private func isDrawn(_ k: Int) -> Bool { k >= min(showFrom, levels) && (rules[k]?.mode ?? .draw) == .draw }

    var shapeCount: Int {
        var copies = 1, all = 0
        for k in present {
            if k > 0 { let on = polytope(k).mirrors; copies *= on.group.count(corner: on.places[position(k)]) }
            if isDrawn(k) { all += copies }
        }
        return all
    }

    func made(sliceTurns: [(Int, Int, Float)], sliceOffset: [Float]) -> PolytopeRepeat {
        var result = PolytopeRepeat(shape: shape, levels: present.dropFirst().map { k in
            let rule = rules[k], on = polytope(k).mirrors
            return .init(group: on.group, corner: on.places[position(k)], ratio: Float(rule?.size ?? size), turn: Float((rule?.turn ?? turn) * .pi / 180),
                         tilt: Float((rule?.tilt ?? tilt) * .pi / 180), shape: rule?.shape ?? shape)
        }, sliceTurns: sliceTurns, sliceOffset: sliceOffset)
        for (i, k) in present.dropFirst().enumerated() { result.levels[i].distance = result.touching(i) * Float(1 + (rules[k]?.gap ?? gap)) }
        // Only now, so that hiding a level moves nothing.
        if !isDrawn(0) { result.shape = .none }
        for (i, k) in present.dropFirst().enumerated() where !isDrawn(k) { result.levels[i].shape = .none }
        // Alone, the shape in the middle still takes its faces from the recipe's polytope.
        if result.levels.isEmpty { result.levels = [.init(group: faces(0), corner: 0, distance: 0, shape: .none)] }
        return result
    }

    /// The app's own, but for those that need what the engine does not draw.
    static let presets: [(title: String, recipe: RepeatRecipe)] = [
        ("Starburst", RepeatRecipe()),
        ("Icosahedral Bloom", RepeatRecipe(polytope: .icosahedron, position: 0, size: 0.3, levels: 4)),
        // Tetrahedra whose corners are where the copies go, each copy reaching its parent's corner.
        ("Sierpinski", RepeatRecipe(shape: .solid(corner: 2), polytope: .tetrahedron, position: 0, size: 0.5, gap: 0.5 / (1 + 0.5 / 3) - 1, levels: 6, showFrom: 6)),
        ("Corner Blocks", RepeatRecipe(shape: .solid(corner: 2), position: 0)),
        ("Only the Tips", RepeatRecipe(polytope: .octahedron, position: 0, size: 0.4, levels: 4, rules: [0: Rule(mode: .hide), 1: Rule(mode: .hide), 2: Rule(mode: .hide)])),
        ("Mixed Symmetry", RepeatRecipe(polytope: .icosahedron, position: 0, size: 0.35, levels: 3, rules: [2: Rule(polytope: .cube, position: 2)])),
    ]
}

struct PolytopeControls: View {
    @Bindable var model: ViewerModel
    private var recipe: RepeatRecipe { model.recipe }
    private var dimension: Int { recipe.polytope.mirrors.group.dimension }
    private var polytopes: [RepeatRecipe.Polytope] { RepeatRecipe.Polytope.all(in: dimension) }

    var body: some View {
        Section("Repeat") {
            Menu("Preset: \(RepeatRecipe.presets.first { $0.recipe == recipe }?.title ?? "Custom")") {
                ForEach(RepeatRecipe.presets, id: \.title) { preset in Button(preset.title) { model.recipe = preset.recipe } }
            }
            LabeledContent("Shapes", value: recipe.shapeCount.formatted(.number.notation(.compactName)))
            Picker("Dimension", selection: Binding { dimension } set: { if $0 != dimension { model.recipe = RepeatRecipe(polytope: $0 == 3 ? .cube : .tesseract, position: $0 - 1, levels: 3) } }) {
                Text(verbatim: "3D").tag(3); Text(verbatim: "4D").tag(4)
            }.pickerStyle(.segmented)
            Picker("Shape", selection: $model.recipe.shape) { shapes(recipe.faces(0)) }
            Picker("On this polytope", selection: $model.recipe.polytope) { ForEach(polytopes, id: \.self) { Text($0.rawValue).tag($0) } }
            Picker("At its", selection: $model.recipe.position) { positions(recipe.polytope) }
            Dial("Size", $model.recipe.size, 0.1...0.7)
            Dial("Gap (0 touches)", $model.recipe.gap, -0.6...0.6)
            Dial("Levels", Binding { Double(recipe.levels) } set: { model.recipe.levels = Int($0) }, 0...8, step: 1)
            Dial("Turn (degrees)", $model.recipe.turn, -180...180)
            Dial("Tilt (degrees)", $model.recipe.tilt, -90...90)
            Dial("Show from level", Binding { Double(recipe.showFrom) } set: { model.recipe.showFrom = Int($0) }, 0...8, step: 1)
            if dimension == 4 {
                Dial("Slice position", $model.polyOffset, -1...1)
                Dial("Slice turn", $model.polyTurn, 0...1.57)
            }
        }
        Section("Each level") { ForEach(0...recipe.levels, id: \.self) { level($0) } }
        Section("Colour") {
            ColorPicker("Colour", selection: $model.polyColor, supportsOpacity: false)
            LevelColors(looks: $model.polyLooks, base: model.polyColor, levels: recipe.levels, model: model)
        }
    }

    @ViewBuilder private func level(_ k: Int) -> some View {
        let rule = Binding { recipe.rules[k] ?? .init() } set: { model.recipe.rules[k] = $0 == .init() ? nil : $0 }
        Picker(k == 0 ? "Middle" : "Level \(k)", selection: rule.mode) {
            ForEach(RepeatRecipe.Mode.allCases.filter { k > 0 || $0 != .skip }, id: \.self) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.segmented)
        if k > 0, rule.wrappedValue.mode != .skip {
            DisclosureGroup("Level \(k)'s own settings") {
                Picker("Shape", selection: rule.shape) { same.tag(PolytopeRepeat.Shape?.none); shapes(recipe.faces(k), as: PolytopeRepeat.Shape?.some) }
                Picker("Polytope", selection: rule.polytope) { same.tag(RepeatRecipe.Polytope?.none); ForEach(polytopes, id: \.self) { Text($0.rawValue).tag(Optional($0)) } }
                Picker("Position", selection: rule.position) { same.tag(Int?.none); positions(recipe.polytope(k), as: Int?.some) }
                own("Size", rule.size, recipe.size, 0.1...0.7)
                own("Gap", rule.gap, recipe.gap, -0.6...0.6)
                own("Turn (degrees)", rule.turn, recipe.turn, -180...180)
                own("Tilt (degrees)", rule.tilt, recipe.tilt, -90...90)
            }
        }
    }
    private var same: Text { Text("Same as the recipe") }

    /// A value the level takes from the recipe until its switch is on.
    @ViewBuilder private func own(_ title: String, _ value: Binding<Double?>, _ usual: Double, _ range: ClosedRange<Double>) -> some View {
        Toggle("Own \(title.lowercased())", isOn: Binding { value.wrappedValue != nil } set: { value.wrappedValue = $0 ? usual : nil })
        if value.wrappedValue != nil { Dial(title, Binding { value.wrappedValue ?? usual } set: { value.wrappedValue = $0 }, range) }
    }
    private func positions<T: Hashable>(_ polytope: RepeatRecipe.Polytope, as tag: @escaping (Int) -> T) -> some View {
        ForEach(0..<dimension, id: \.self) { Text(polytope.title(of: $0)).tag(tag($0)) }
    }
    private func positions(_ polytope: RepeatRecipe.Polytope) -> some View { positions(polytope) { $0 } }
    @ViewBuilder private func shapes<T: Hashable>(_ group: MirrorGroup, as tag: @escaping (PolytopeRepeat.Shape) -> T) -> some View {
        Text("Ball").tag(tag(.ball))
        ForEach(0..<group.dimension, id: \.self) { Text(group.solid($0)).tag(tag(.solid(corner: $0))) }
    }
    private func shapes(_ group: MirrorGroup) -> some View { shapes(group) { $0 } }
}

private extension MirrorGroup {
    /// The solid whose faces look at corner `i` of the chamber.
    func solid(_ i: Int) -> String {
        switch self {
        case .tetrahedron: ["Tetrahedron, upside down", "Cube", "Tetrahedron"][i]
        case .cube: ["Octahedron", "Rhombic dodecahedron", "Cube"][i]
        case .icosahedron: ["Dodecahedron", "Rhombic triacontahedron", "Icosahedron"][i]
        default: "Solid with \(count(corner: i)) cells"
        }
    }
}
