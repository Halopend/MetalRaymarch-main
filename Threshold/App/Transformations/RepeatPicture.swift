//
//  RepeatPicture.swift
//  Threshold
//
//  The repeat as balls on its polytope, with handles for Size and Gap.
//

import SwiftUI
import simd

struct RepeatPicture: View {
    let recipe: PrimitiveRepeat
    let formula: FormulaParams
    let gradient: GradientColorMap
    /// The level whose settings are open. The others are drawn fainter.
    let chosen: Int?
    /// New Size and Gap for level 1. nil leaves one as it is.
    let write: (_ size: Float?, _ gap: Float?) -> Void

    private enum Handle { case size, gap }
    /// What is held, and how the picture was framed then: it must not rescale under the hand.
    @State private var held: (handle: Handle, unit: Double)?

    struct Ball {
        let place: SIMD3<Float>, radius: Float, level: Int
    }

    struct Model {
        var balls: [Ball] = []
        /// The polytope of level 1, through the places its copies sit at.
        var wires: [(SIMD3<Float>, SIMD3<Float>)] = []
        /// The copy the handles are on.
        var grip: Ball?
        var reach: Float = 1
    }

    /// Enough balls to read the pattern. The scene itself shows the rest.
    private nonisolated static let budget = 900

    nonisolated static func model(_ recipe: PrimitiveRepeat, _ formula: FormulaParams) -> Model {
        var on = recipe
        on.isEnabled = true
        guard let plan = on.resolved(for: formula) else { return Model() }
        /// The part of space one mirror image fills: what reaches past its walls is cut off by the shader.
        struct Part {
            let place: SIMD3<Float>, scale: Float, walls: [SIMD3<Float>]
            func holds(_ p: SIMD3<Float>) -> Bool { walls.allSatisfy { simd_dot($0, p - place) >= -1e-3 * scale } }
        }
        struct Frame { let turn: simd_float3x3, place: SIMD3<Float>, scale: Float; var parts: [Part] = [] }
        var model = Model()
        func radius(_ shape: RepeatLevelShape, _ u: SIMD3<Float>) -> Float {
            shape.kind.contactExtent(along: u, shape.a, shape.b)
        }
        let first = plan.guide, along = first.frame.points[first.position.index]
        let parent = radius(plan.parentShape, along) * plan.parentScale
        if plan.parentIsDrawn { model.balls.append(Ball(place: .zero, radius: parent, level: 0)) }
        model.reach = parent
        var last = [Frame(turn: matrix_identity_float3x3, place: .zero, scale: 1)]
        for (index, level) in plan.levels.enumerated() {
            // The mirror images of the first copy: the shader folds all of them onto it.
            var images: [(turn: simd_float3x3, centre: SIMD3<Float>)] = [(matrix_identity_float3x3, level.centre)]
            let mirrors = level.frame.mirrors.map { n in
                simd_float3x3(SIMD3(1, 0, 0) - 2 * n.x * n, SIMD3(0, 1, 0) - 2 * n.y * n, SIMD3(0, 0, 1) - 2 * n.z * n)
            }
            // A turned copy, or one with another polytope on it, differs from its own mirror images, and each shows in its part.
            let after = index + 1 < plan.levels.count && !level.isNested ? plan.levels[index + 1] : nil
            let differs = after.map { level.turn != 0 || level.tilt != 0 || $0.polytope != level.polytope || $0.sides != level.sides } ?? false
            func isNew(_ turn: simd_float3x3, _ centre: SIMD3<Float>) -> Bool {
                !images.contains { image in
                    differs ? (0..<3).allSatisfy { simd_distance(image.turn[$0], turn[$0]) < 1e-3 }
                        : simd_distance(image.centre, centre) < 1e-3 * max(level.distance, 1e-3)
                }
            }
            var next = 0
            while next < images.count {
                for mirror in mirrors {
                    let turn = mirror * images[next].turn, centre = mirror * images[next].centre
                    if isNew(turn, centre) { images.append((turn, centre)) }
                }
                next += 1
            }
            guard last.count * images.count <= (differs || last.contains { !$0.parts.isEmpty } ? 4 * budget : budget) else { break }
            let own = simd_float3x3(level.rotation.inverse), extent = radius(level.shape, level.frame.points[level.position.index])
            let grown = last.flatMap { frame in
                images.compactMap { image -> Frame? in
                    let place = frame.place + frame.scale * (frame.turn * image.centre)
                    guard frame.parts.allSatisfy({ $0.holds(place) }) else { return nil }
                    var grown = Frame(turn: frame.turn * image.turn * own, place: place, scale: frame.scale * level.ratio, parts: frame.parts)
                    if differs {
                        let turn = frame.turn * image.turn
                        grown.parts.append(Part(place: frame.place, scale: frame.scale, walls: level.frame.mirrors.map { turn * $0 }))
                    }
                    return grown
                }
            }
            guard model.balls.count + grown.count <= 2 * budget else { break }
            var drawn: Set<SIMD3<Int32>> = []
            for frame in grown {
                model.reach = max(model.reach, simd_length(frame.place) + extent * frame.scale)
                // Mirror images of one place are one copy.
                let key = SIMD3<Int32>((frame.place / max(extent * frame.scale, 1e-4) * 50).rounded(.toNearestOrAwayFromZero))
                if level.isDrawn, drawn.insert(key).inserted { model.balls.append(Ball(place: frame.place, radius: extent * frame.scale, level: level.number)) }
            }
            if level.number == first.number, !level.isNested {
                // Toward the right, where the names have room, and not behind the parent.
                model.grip = grown.map { Ball(place: $0.place, radius: extent * $0.scale, level: level.number) }
                    .max { Self.turned($0.place).x < Self.turned($1.place).x }
            }
            // Kepler's solids share the parent's centre: nothing grows on a copy.
            if !level.isNested { last = grown }
        }
        let site = first.frame.radius(first.position)
        let corners = first.frame.directions(.corners), size = parent / (site > 0 ? site : 0.45)
        model.wires = first.frame.edges(corners: corners).map { (corners[$0.0] * size, corners[$0.1] * size) }
        return model
    }

    /// x and y on the picture, z toward the viewer.
    private nonisolated static func turned(_ v: SIMD3<Float>) -> SIMD3<Float> {
        let x = v.x * cos(0.5) + v.z * sin(0.5), z = v.z * cos(0.5) - v.x * sin(0.5)
        return SIMD3(x, v.y * cos(0.38) - z * sin(0.38), z * cos(0.38) + v.y * sin(0.38))
    }

    /// The color a level has with Color by Level on, or its own.
    static func color(of level: Int, in recipe: PrimitiveRepeat, _ gradient: GradientColorMap) -> Color {
        let rule = recipe.rule(level), count = Float(Int(recipe.levels.rounded(.up)) + 1)
        return Color(rgb: rule.ownColour ?? gradient.evaluate(at: rule.colour ?? (Float(level) + 0.5) / count))
    }

    var body: some View {
        let model = Self.model(recipe, formula)
        GeometryReader { box in
            let unit = held?.unit ?? 0.47 * Double(min(box.size.width, box.size.height)) / Double(max(model.reach, 1e-3))
            Canvas { context, size in draw(model, context, size, unit) }
                .overlay { if chosen == nil, let grip = model.grip { handles(grip, box.size, unit) } }
                .coordinateSpace(.named("repeat"))
        }
        .background(Color(red: 0.05, green: 0.053, blue: 0.066))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .environment(\.layoutDirection, .leftToRight)
        .environment(\.colorScheme, .dark)
        .accessibilityHidden(true)   // the sliders beside it do the same
    }

    private func at(_ v: SIMD3<Float>, _ size: CGSize, _ unit: Double) -> CGPoint {
        let t = Self.turned(v)
        return CGPoint(x: size.width / 2 + Double(t.x) * unit, y: size.height / 2 - Double(t.y) * unit)
    }

    private func draw(_ model: Model, _ context: GraphicsContext, _ size: CGSize, _ unit: Double) {
        func wires(inFront: Bool) {
            for (a, b) in model.wires where (Self.turned(a).z + Self.turned(b).z > -1e-3) == inFront {
                var line = Path()
                line.move(to: at(a, size, unit))
                line.addLine(to: at(b, size, unit))
                context.stroke(line, with: .color(.white.opacity(inFront ? 0.5 : 0.2)),
                               style: StrokeStyle(lineWidth: 1.2, dash: inFront ? [] : [4, 4]))
            }
        }
        let colors = Dictionary(uniqueKeysWithValues: Set(model.balls.map(\.level)).map { ($0, Self.color(of: $0, in: recipe, gradient)) })
        wires(inFront: false)
        for ball in model.balls.sorted(by: { Self.turned($0.place).z < Self.turned($1.place).z }) {
            let p = at(ball.place, size, unit), r = max(Double(ball.radius) * unit, 0.6)
            let circle = Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
            let color = (colors[ball.level] ?? .gray).opacity(chosen == nil || chosen == ball.level ? 1 : 0.35)
            context.fill(circle, with: .color(.black))
            context.fill(circle, with: .radialGradient(Gradient(colors: [color, color.opacity(0.35)]),
                                                       center: CGPoint(x: p.x - r * 0.35, y: p.y - r * 0.4),
                                                       startRadius: 0, endRadius: r * 1.5))
            // Dark colors still show where they end.
            context.stroke(circle, with: .color(.white.opacity(0.18)), lineWidth: 0.5)
        }
        wires(inFront: true)
    }

    private func handles(_ grip: Ball, _ size: CGSize, _ unit: Double) -> some View {
        let centre = at(grip.place, size, unit), origin = CGPoint(x: size.width / 2, y: size.height / 2)
        let edge = CGPoint(x: centre.x, y: centre.y - Double(grip.radius) * unit)
        return ZStack {
            Path { $0.move(to: centre); $0.addLine(to: edge) }.stroke(.white, lineWidth: 1.5).allowsHitTesting(false)
            if !recipe.isKepler {
                knob("Gap", at: centre, nameDown: 5) { place in
                    // How much further out along the copy's own direction.
                    let out = CGVector(dx: centre.x - origin.x, dy: centre.y - origin.y), length = out.dx * out.dx + out.dy * out.dy
                    guard length > 1 else { return }
                    let share = ((place.x - origin.x) * out.dx + (place.y - origin.y) * out.dy) / length
                    let gap = Float(share) * (1 + recipe.gap) - 1, range = PrimitiveRepeat.gapRange
                    write(nil, abs(gap) < 0.02 ? 0 : min(max(gap, range.lowerBound), range.upperBound))
                } start: { held = (.gap, unit) }
            }
            knob("Size", at: edge, nameDown: -5) { place in
                let share = Float(max(centre.y - place.y, 1) / max(centre.y - edge.y, 1)), range = PrimitiveRepeat.sizeRange
                write(min(max(recipe.size * share, range.lowerBound), range.upperBound), nil)
            } start: { held = (.size, unit) }
        }
    }

    private func knob(_ name: LocalizedStringKey, at place: CGPoint, nameDown: CGFloat, move: @escaping (CGPoint) -> Void,
                      start: @escaping () -> Void) -> some View {
        Circle().fill(.white).stroke(.black.opacity(0.6), lineWidth: 2)
            .frame(width: 14, height: 14)
            .overlay(alignment: .leading) {
                Text(name).font(.caption.weight(.semibold)).foregroundStyle(.white).shadow(color: .black, radius: 2)
                    .fixedSize().offset(x: 19, y: nameDown)
            }
            .frame(width: 22, height: 22)
            .contentShape(Circle().inset(by: -6))
            .position(place)
            .highPriorityGesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("repeat"))
                .onChanged { if held == nil { start() }; move($0.location) }
                .onEnded { _ in held = nil })
    }
}
