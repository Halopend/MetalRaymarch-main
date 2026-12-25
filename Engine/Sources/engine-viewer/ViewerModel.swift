import Observation
import SwiftUI
import VerifiedEngine
import simd

@Observable @MainActor
final class ViewerModel {
    enum Stage: String, CaseIterable { case overview = "Overview", polytopes = "Polytopes" }
    /// `engine-viewer --polytopes` starts there.
    var stage = CommandLine.arguments.contains("--polytopes") ? Stage.polytopes : .overview
    // Polytope repeat
    var polyDimension = 3 { didSet { if polyDimension != oldValue { levels = levels.map { var l = $0; l.group = MirrorGroup.all(in: polyDimension)[0]; l.corner = 0; if case .solid = l.shape { l.shape = .solid(corner: 0) }; return l }; if case .solid = polyShape { polyShape = .solid(corner: 0) } } } }
    var polyShape = PolytopeRepeat.Shape.solid(corner: 1)
    var levels = [PolytopeRepeat.Level(group: .icosahedron, corner: 0, distance: 1.25, ratio: 0.38, turn: 0.4, shape: .solid(corner: 2)),
                  PolytopeRepeat.Level(group: .cube, corner: 2, distance: 1.2, ratio: 0.42, turn: 0.5, shape: .solid(corner: 0)),
                  PolytopeRepeat.Level(group: .tetrahedron, corner: 0, distance: 1.1, ratio: 0.45, shape: .ball)]
    var polyOffset = 0.12
    var polyTurn = 0.5
    var polyColor = Color(red: 0.75, green: 0.6, blue: 0.95)
    // Left repeat
    var showsCube = true
    var cubeShape = RepeatShape.ball
    var cubeLevels = 5.0
    var cubeRatio = 0.42
    var cubeSite = 1.3
    var cubeColor = Color(red: 0.95, green: 0.55, blue: 0.25)
    // Right repeat, cut from more dimensions
    var showsSlice = true
    var sliceShape = RepeatShape.ball
    var sliceDimension = 4
    var sliceLevels = 4.0
    var sliceRatio = 0.42
    var sliceOffset = 0.12
    var sliceTurn = 0.5
    var sliceColor = Color(red: 0.3, green: 0.65, blue: 0.95)
    // One solid, instead of the Mandelbox
    var solid: RegularSolid?
    var solidOffset = 0.0
    var solidTurn = 0.4
    var solidColor = Color(red: 0.55, green: 0.8, blue: 0.5)
    // Mandelbox
    var showsBox = true
    var boxScale = 2.0
    var boxInner = 0.25
    var boxIterations = 12.0
    var boxColor = Color(red: 0.85, green: 0.82, blue: 0.75)
    // Light
    var lightAngle = 45.0
    var lightHeight = 50.0
    var ambient = 0.25
    // Engine
    var solves = true
    var sharesRays = true
    var sharesShadows = true
    var resolution = 1.0
    var turns = false
    // Camera
    var orbit = SIMD2<Double>(0.14, 0.3)
    var distance = 9.0

    // What the last frames measured
    var milliseconds = 0.0
    var compiles = 0
    var compileSeconds = 0.0
    var size = SIMD2<Int>()
    var message: String?

    private let cubeID = Node(.cubeRepeat(CubeRepeat(levels: 0)))
    private let sliceID = Node(.cubeRepeat(CubeRepeat(levels: 0)))
    private let boxID = Node(.formula(.mandelbox()))
    private let polyID = Node(.cubeRepeat(CubeRepeat(levels: 0)))
    private let solidID = Node(.cubeRepeat(CubeRepeat(levels: 0)))
    private static let tilt = simd_quatf(angle: 0.5, axis: simd_normalize(SIMD3<Float>(1, 0.4, 0.2)))

    var scene: VerifiedEngine.Scene {
        var nodes: [Node] = []
        if stage == .polytopes {
            var node = polyID
            node.content = .polytopeRepeat(PolytopeRepeat(shape: polyShape, levels: levels, sliceTurns: [(0, 3, Float(polyTurn)), (1, 3, 0.7 * Float(polyTurn))], sliceOffset: [Float(polyOffset)]))
            node.placement = Placement(scale: 1.9, rotation: Self.tilt); node.color = linear(polyColor); nodes.append(node)
        }
        let showsCube = showsCube && stage == .overview, showsSlice = showsSlice && stage == .overview, showsBox = showsBox && stage == .overview, solid = stage == .overview ? solid : nil
        if showsCube {
            var node = cubeID
            node.content = .cubeRepeat(CubeRepeat(shape: cubeShape, levels: Int(cubeLevels), ratio: Float(cubeRatio), site: Float(cubeSite)))
            node.placement = Placement(position: SIMD3(-3.6, -0.2, 1.2), scale: 1.05, rotation: Self.tilt); node.color = linear(cubeColor); nodes.append(node)
        }
        if showsSlice {
            var node = sliceID
            node.content = .cubeRepeat(CubeRepeat(shape: sliceShape, dimension: sliceDimension, levels: Int(sliceLevels), ratio: Float(sliceRatio),
                                                  sliceTurns: [(0, 3, Float(sliceTurn)), (1, 3, 0.7 * Float(sliceTurn)), (2, 4, Float(sliceTurn))], sliceOffset: [Float(sliceOffset), Float(sliceOffset)]))
            node.placement = Placement(position: SIMD3(3.7, -0.3, 1.0), scale: 1.05, rotation: Self.tilt); node.color = linear(sliceColor); nodes.append(node)
        }
        if let solid {
            var node = solidID
            node.content = .solid(Solid(solid, sliceTurns: [(0, 3, Float(solidTurn)), (1, 3, 0.6 * Float(solidTurn))], sliceOffset: [Float(solidOffset)]))
            node.placement = Placement(position: SIMD3(0, 0.1, 2.4), scale: 0.9, rotation: Self.tilt); node.color = linear(solidColor); nodes.append(node)
        }
        if showsBox {
            var node = boxID
            node.content = .formula(.mandelbox(scale: Float(boxScale), innerRadiusSquared: Float(boxInner), iterations: Int(boxIterations)))
            node.placement = Placement(position: SIMD3(0, 0, -1.5), scale: 0.3); node.color = linear(boxColor); nodes.append(node)
        }
        let a = lightAngle * .pi / 180, h = lightHeight * .pi / 180
        return VerifiedEngine.Scene(nodes: nodes, light: SIMD3(Float(cos(h) * sin(a)), Float(sin(h)), Float(cos(h) * cos(a))), ambient: Float(ambient))
    }

    var camera: Camera {
        let c = cos(orbit.y)
        return Camera(eye: SIMD3(Float(distance * c * sin(orbit.x)), Float(distance * sin(orbit.y)), Float(distance * c * cos(orbit.x))))
    }

    func drag(_ dx: Double, _ dy: Double) {
        orbit.x -= dx * 0.006
        orbit.y = min(max(orbit.y + dy * 0.006, -1.5), 1.5)
    }
    func zoom(_ amount: Double) { distance = min(max(distance * exp(-amount * 0.01), 2.2), 40) }
    func resetCamera() { orbit = SIMD2(0.14, 0.3); distance = 9 }

    private func linear(_ color: Color) -> SIMD3<Float> {
        let c = color.resolve(in: EnvironmentValues())
        return SIMD3(c.linearRed, c.linearGreen, c.linearBlue)
    }
}
