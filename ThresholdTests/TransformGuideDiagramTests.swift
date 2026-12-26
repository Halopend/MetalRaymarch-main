import Metal
import simd
import Testing
@testable import Threshold

@Suite("Transform guide diagrams")
struct TransformGuideDiagramTests {
    private typealias V = SIMD3<Double>

    @Test("Every hollow start is pickable and remains in its plot during a drag")
    func guideHandles() throws {
        let interactive: Set<SpaceWarpKind> = [
            .mirror, .offsetFold, .mengerFold, .boxFold, .planeFold, .tiling,
            .inversion, .shells, .scaleRepeat, .scale, .rotate, .mandelboxStep, .coxeter, .icosahedralCut,
            .vortex, .spiralRepeat, .juliaStep, .pinchBulge, .helicalRepeat,
            .ringWrap, .rotate4D, .mobius
        ]
        for kind in SpaceWarpKind.allCases {
            let op = SpaceWarpOpValue(kind: kind)
            for width in [190.0, 260.0] {
                let size = CGSize(width: width, height: 156)
                let handle = TransformGuideArt.handle(op, time: 2.2, turn: 0, size: size, point: nil)
                #expect((handle != nil) == interactive.contains(kind))
                guard let handle else { continue }
                let centre = handle.projection.pt(handle.point)
                #expect(handle.hitTest(centre, tolerance: 13))
                #expect(!handle.hitTest(CGPoint(x: centre.x + 24, y: centre.y), tolerance: 22))
                for offset in [CGSize(width: 3, height: 4), CGSize(width: 900, height: -600)] {
                    let moved = handle.moved(by: offset)
                    let turned = try #require(TransformGuideArt.handle(op, time: 2.2, turn: 1.3,
                                                                      size: size, point: moved))
                    #expect(simd_distance(moved, turned.point) < 1e-6)
                    let plot = CGRect(origin: .zero, size: turned.projection.size)
                    #expect(plot.contains(turned.projection.pt(turned.point)))
                }
            }
        }
    }

    @Test("Dragging tracks the cursor through camera turns and tilted tilings")
    func dragProjection() {
        let delta = CGSize(width: 19, height: -12)
        for yaw in [0, 0.88, 2.3, -1.2] {
            let camera = GuideProjection(size: CGSize(width: 260, height: 156), yaw: yaw, tilt: 1)
            for plane in [GuideHandle.Plane.screen, .horizontal] {
                let start = GuideHandle(projection: camera, point: V(0.1, 0, 0.25), plane: plane)
                let end = start.moved(by: delta)
                let a = camera.pt(start.point), b = camera.pt(end)
                #expect(abs(b.x - a.x - delta.width) < 1e-6)
                #expect(abs(b.y - a.y - delta.height) < 1e-6)
                if plane == .horizontal {
                    #expect(end.y == 0)
                } else {
                    #expect(abs(camera.view(end).z - camera.view(start.point).z) < 1e-6)
                }
            }
        }
    }

    @MainActor
    @Test("Slider comparisons preserve the starting value and end with the matching control")
    func sliderComparisons() {
        let focus = TransformGuideFocus()
        var op = warpOp(.inversion)
        focus.edit(true, op: op, field: .param1)
        op.p1 = 2.5
        #expect(focus.initial?.p1 == 1)
        #expect(TransformGuideArt.comparison(op, field: focus.field) != nil)
        focus.edit(true, op: op, field: .axisY)
        focus.edit(false, op: op, field: .param1)
        focus.edit(false, op: warpOp(.inversion), field: .axisY)
        #expect(focus.field == .axisY)
        focus.edit(false, op: op, field: .axisY)
        #expect(focus.initial == nil && focus.field == nil && focus.beganAt == nil)
        #expect(TransformGuideArt.comparison(op, field: .strength) == nil)
        for kind in [SpaceWarpKind.sphereFold, .circle, .twist, .ripple, .kaleidoscope] {
            for field in kind.musicFields {
                #expect(TransformGuideArt.comparison(warpOp(kind), field: field) == nil)
            }
        }
    }

    @Test("The complete Ripple sheets fit for every camera angle")
    func rippleBounds() {
        for phase: Float in [-180, -90, 0, 90, 180] {
            let profile = TransformGuideArt.rippleProfile(warpOp(.ripple, strength: 2, p2: phase))
            #expect(profile.heights.count == 15)
            for height in profile.heights {
                #expect(height * height + 2 * 0.6 * 0.6 < profile.extent * profile.extent)
            }
        }
    }

    @Test("Paired views keep the original sample and enough plot width on narrow cards")
    func pairedGuides() throws {
        for kind in SpaceWarpKind.allCases {
            let size = CGSize(width: kind == .mengerFold ? 59 : 92, height: 134)
            let initial = warpOp(kind)
            let p = V(0.35, -0.25, 0)
            guard TransformGuideArt.handle(initial, time: 2.2, turn: 0, size: size, point: p) != nil else { continue }
            for field in kind.musicFields where TransformGuideArt.comparison(initial, field: field) != nil {
                var op = initial
                op[field] = kind.range(for: field).upperBound
                let h = try #require(TransformGuideArt.comparisonHandle(op, initial: initial, field: field,
                                                                       turn: 0.4, size: size, point: p))
                #expect(h.projection.size == size)
                #expect(h.point == p)
                #expect(CGRect(origin: .zero, size: size).contains(h.projection.pt(p)))
            }
        }
    }

    @Test("Angle dials use degrees and Coxeter keeps the plate and visible size control")
    func angleAndSize() throws {
        let angle = warpOp(.rotate, strength: -90)
        let source = warpOp(.icosahedralCut, axis: SIMD3(0, 1, -.pi / 2))
        #expect(abs(TransformGuideArt.guideAngle(angle) - TransformGuideArt.guideAngle(source)) < 1e-6)
        let dial = try #require(TransformGuideArt.comparison(source, field: .axisZ))
        #expect(dial.value(source, .axisZ) == "-90°")
        #expect(TransformGuideArt.comparison(warpOp(.coxeter), field: .axisY) == nil)
        #expect(TransformGuideArt.comparison(warpOp(.coxeter, p1: 4, p2: 3, axis: SIMD3(4, 1, 0)),
                                             field: .axisY)?.title == "Cell Size")
        for p: Float in [4, 7] {
            let initial = warpOp(.coxeter, p1: p, p2: p == 4 ? 4 : 3)
            let detail = try #require(TransformGuideArt.comparison(initial, field: .axisY))
            #expect(detail.title == (p == 4 ? "Tile Size" : "Ball Radius"))
            let size = CGSize(width: 92, height: 134)
            var op = initial
            op.axis.z = 1.25
            let h = try #require(TransformGuideArt.comparisonHandle(op, initial: initial, field: .axisZ,
                                                                   turn: 0.4, size: size, point: nil))
            let live = TransformGuideArt.coxeterHandle(op, time: 2.2, turn: 0.4, size: size, point: nil)
            #expect(h.projection.yaw == live.projection.yaw)
            #expect(h.point.y == 0)
            op.axis.y = 0.1
            let small = try #require(TransformGuideArt.comparisonHandle(op, initial: initial, field: .axisY,
                                                                       turn: 0, size: size, point: h.point))
            #expect(simd_length(small.point) <= (p == 4 ? 0.261 : 0.097))
        }
    }

    @Test("The detail panel distinguishes unit axes from raw displacement")
    func directions() {
        for kind in [SpaceWarpKind.bend, .rotate, .planeFold] {
            #expect(TransformGuideArt.components(warpOp(kind, axis: .zero)) == V(0, 1, 0))
            let axis = TransformGuideArt.components(warpOp(kind, axis: SIMD3(0, 0.3, -0.4)))
            #expect(simd_distance(axis, V(0, 0.6, -0.8)) < 1e-6)
        }
        let move = warpOp(.translate, strength: 0.25, axis: SIMD3(2, -1, 0))
        #expect(TransformGuideArt.components(move) == V(0.5, -0.25, 0))
    }

    @Test("Menger connections match the sorted target and partial blend")
    func sortAndBlend() {
        let point = V(-0.4, -0.85, -0.2)
        #expect(TransformGuideArt.mengerOrder(point) == [1, 0, 2])
        #expect(TransformGuideArt.mengerOrder(V(-1, 1, 2)) == [2, 0, 1])
        let target = V(0.85, 0.4, 0.2)
        for amount: Float in [0, 0.35, 1, 2] {
            let actual = TransformGuideArt.coordinateFold(point, op: warpOp(.mengerFold, strength: amount))
            #expect(simd_distance(actual, point + (target - point) * Double(min(amount, 1))) < 1e-6)
        }
    }

    @Test("Changing Radius bends the same grid on the same scale")
    func inversionComparison() throws {
        let initial = warpOp(.inversion)
        let size = CGSize(width: 127, height: 134)
        let h = try #require(TransformGuideArt.comparisonHandle(initial, initial: initial, field: .param1,
                                                               turn: 0, size: size, point: nil))
        var larger = initial
        larger.p1 = 2
        let moved = try #require(TransformGuideArt.comparisonHandle(larger, initial: initial, field: .param1,
                                                                   turn: 0, size: size, point: nil))
        #expect(moved.point == h.point)
        #expect(moved.projection.scale == h.projection.scale)
        let p = V(1, 0, 0)
        #expect(TransformGuideArt.InversionSlice(initial).mapped(p) == p)
        #expect(TransformGuideArt.InversionSlice(larger, initial: initial, field: .param1).mapped(p) == p * 4)
        larger.strength = 0
        #expect(TransformGuideArt.InversionSlice(larger).mapped(p) == p)
    }

    @Test("Captions distinguish inactive axes, partial folds and honeycombs")
    func captions() {
        #expect(TransformGuideArt.caption(warpOp(.mirror, axis: .zero)).contains("off"))
        #expect(TransformGuideArt.caption(warpOp(.mirror, axis: SIMD3(1, 0, 0.5))).contains("Z 50"))
        #expect(TransformGuideArt.caption(warpOp(.shells)).contains("distance"))
        #expect(TransformGuideArt.caption(warpOp(.icosahedralCut, strength: 0.5)).contains("50"))
        #expect(TransformGuideArt.caption(warpOp(.coxeter, axis: SIMD3(4, 2, 0))).contains("{5,3,4}"))
    }

    @Test("The hyperbolic probe stays inside the disk and zero strength preserves its input")
    func hyperbolicProbe() {
        var op = warpOp(.coxeter, p1: 7, p2: 3, axis: SIMD3(0, 2, 0.5))
        // Includes t = 11, when both oscillations previously crossed the rim.
        for i in 0...600 {
            let sample = TransformGuideArt.coxeterProbe(op, time: Double(i) / 30)
            #expect(simd_length(sample.input) < 2 && simd_length(sample.output) < 2)
        }
        op.strength = 0
        let sample = TransformGuideArt.coxeterProbe(op, time: 2.2)
        #expect(sample.output == sample.input)
    }

    @Test("The shaded angle is one equal division of a half-turn and agrees with the packed mirrors")
    func mirrorAngles() throws {
        for order in 2...8 {
            let angle = CoxeterDynkinDiagram.mirrorAngleRadians(order: order)
            #expect(abs(Double(order) * angle - .pi) < 1e-12)
            let m = coxeterMirrors(p: Float(order), q: 3)
            #expect(abs(Double(m.p1) + cos(angle)) < 1e-6)
            #expect(abs(Double(m.p2) - sin(angle)) < 1e-6)
            let qMirror = coxeterMirrors(p: 2, q: Float(order))
            #expect(abs(Double(qMirror.axisX) + cos(angle)) < 1e-6)
        }
        for order in coxeterHoneycombOrders(p: 4, q: 3) {
            let m = try #require(coxeterHoneycombMirrors(p: 4, q: 3, r: Float(order)))
            let normalZ = sqrt(1 - Double(m.p2 * m.p2))
            let ratio = m.axisY == 0 ? 1 : Double(m.axisX / m.axisY)
            let angle = CoxeterDynkinDiagram.mirrorAngleRadians(order: order)
            #expect(abs(normalZ * ratio - cos(angle)) < 1e-6)
        }
    }

    @Test("Schläfli buttons step through valid orders and stop at the ends")
    func schlafliOrderButtons() {
        for p in 2...8 {
            for q in 2...8 {
                let symbol = [p, q]
                for angle in [CoxeterAngle.p, .q] {
                    #expect(angle.availableOrders(in: symbol) == Array(2...8))
                    let value = symbol[angle.rawValue]
                    #expect(angle.nextOrder(in: symbol, increase: false) == (value > 2 ? value - 1 : nil))
                    #expect(angle.nextOrder(in: symbol, increase: true) == (value < 8 ? value + 1 : nil))
                }
                let choices = [0] + coxeterHoneycombOrders(p: p, q: q)
                #expect(CoxeterAngle.r.availableOrders(in: symbol) == choices)
                for (i, r) in choices.enumerated() {
                    let orders = r == 0 ? symbol : symbol + [r]
                    #expect(CoxeterAngle.r.nextOrder(in: orders, increase: false) == choices[..<i].last)
                    #expect(CoxeterAngle.r.nextOrder(in: orders, increase: true) == choices[(i + 1)...].first)
                }
            }
        }
    }

    @Test("Schläfli wedges meet both mirrors at the correct angle in every supported chamber")
    func mirrorJunctions() throws {
        #expect(CoxeterAngle.p.mirrors == 0...1)
        #expect(CoxeterAngle.q.mirrors == 1...2)
        #expect(CoxeterAngle.r.mirrors == 2...3)
        let size: Float = 1.7
        for p in 2...8 {
            for q in 2...8 {
                let tiling = coxeterMirrors(p: Float(p), q: Float(q), size: size)
                let cells = try coxeterHoneycombOrders(p: p, q: q).map { r in
                    let mirrors = try #require(coxeterHoneycombMirrors(p: Float(p), q: Float(q), r: Float(r), size: size))
                    return (r, mirrors)
                }
                for (r, m) in [(0, tiling)] + cells {
                    let fold = TransformGuideArt.CoxeterFold(m)
                    let geometry = TransformGuideArt.CoxeterChamber(fold, size: Double(size))
                    let op = warpOp(.coxeter, p1: Float(p), p2: Float(q), axis: SIMD3(Float(r), size, 1.24))
                    for link in CoxeterAngle.allCases {
                        if link == .r && !fold.honeycomb {
                            #expect(geometry.junction(link) == nil)
                            #expect(geometry.wedge(link) == nil)
                            continue
                        }
                        let point = try #require(geometry.junction(link))
                        let wedge = try #require(geometry.wedge(link))
                        let order = [p, q, r][link.rawValue]
                        #expect(wedge.vertex == point)
                        #expect(abs(wedge.radians - .pi / Double(order)) < 1e-5)
                        // Measure the opening on the actual canvas, including
                        // the camera's tilt and a nonzero Source Angle.
                        let camera = TransformGuideArt.coxeterCamera(op, highlight: link, turn: 0)
                        let plot = CGSize(width: 190, height: 156)
                        let handle = try #require(TransformGuideArt.handle(op, time: 2.2, turn: 0, size: plot,
                                                                          point: .zero, coxeterCamera: camera))
                        let projection = handle.projection
                        let centre = projection.pt(point)
                        func projected(_ ray: V) -> SIMD2<Double> {
                            let tip = projection.pt(point + ray * (29 / projection.scale))
                            return SIMD2(tip.x - centre.x, tip.y - centre.y)
                        }
                        let a = projected(wedge.first), b = projected(wedge.last)
                        #expect(abs(simd_length(a) - 29) < 1e-6)
                        // Match the Schläfli fan's rightward baseline and
                        // upward opening (screen y increases downwards).
                        #expect(abs(b.x - 29) < 1e-6 && abs(b.y) < 1e-6)
                        #expect(a.y < 0)
                        let drag = handle.moved(by: CGSize(width: 3, height: -5))
                        let screen = projection.pt(drag)
                        #expect(abs(screen.x - plot.width / 2 - 3) < 1e-6)
                        #expect(abs(screen.y - plot.height / 2 + 5) < 1e-6)
                        let opening = acos(simd_dot(simd_normalize(a), simd_normalize(b)))
                        #expect(abs(opening - .pi / Double(order)) < 1e-5)
                        // Undo the plate's display transform before checking the
                        // planes and inversion spheres in Metal coordinates.
                        func local(_ u: V) -> V { fold.plate ? V(u.x, -u.z, 0) : u }
                        let v = local(point)
                        for index in link.mirrors {
                            let normal: V
                            if (index == 2 && fold.plate) || index == 3 {
                                let axis = fold.plate ? V(0, 1, 0) : V(0, 0, 1)
                                let offset = Double(m.axisX)
                                let error = fold.flat ? simd_dot(axis, v) - offset
                                    : simd_distance(v, axis * offset) - abs(Double(m.axisY))
                                #expect(abs(error) < 1e-5)
                                normal = fold.flat ? -axis : simd_normalize(v - axis * offset)
                            } else {
                                normal = [V(1, 0, 0), V(fold.n1), V(fold.n2)][index]
                                #expect(abs(simd_dot(normal, v)) < 1e-5)
                            }
                            let first = index == link.mirrors.lowerBound
                            let ray = first ? wedge.first : wedge.last
                            let other = first ? wedge.last : wedge.first
                            #expect(abs(simd_length(ray) - 1) < 1e-6)
                            #expect(abs(simd_dot(normal, local(ray))) < 1e-6)
                            #expect(simd_dot(normal, local(other)) > 0)
                        }
                    }
                }
            }
        }
    }

    @Test("Coxeter camera takes the short turn, can be redirected and keeps the point draggable")
    func wedgeCamera() throws {
        let op = warpOp(.coxeter, p1: 4, p2: 3, axis: SIMD3(4, 1, 0.8))
        let from = TransformGuideArt.coxeterCamera(op, highlight: nil, turn: 4 * .pi)
        let p = TransformGuideArt.coxeterCamera(op, highlight: .p, turn: 0)
        let r = TransformGuideArt.coxeterCamera(op, highlight: .r, turn: 0)
        let now = Date()
        let move = CoxeterCamera.Move(from: from, began: now)
        let middle = move.view(to: p, at: now.addingTimeInterval(0.2))
        #expect(middle.tilt < from.tilt && middle.tilt > p.tilt)
        #expect(middle.yaw < from.yaw && middle.yaw > 4 * .pi)
        #expect(abs(middle.roll) > 0 && abs(middle.roll) < abs(p.roll))
        let wrap = CoxeterCamera.Move(from: CoxeterCamera(yaw: 0, tilt: 0, roll: .pi - 0.1), began: now)
        let across = wrap.view(to: CoxeterCamera(yaw: 0, tilt: 0, roll: 0.1 - .pi), at: now.addingTimeInterval(0.21))
        #expect(abs(across.roll - .pi) < 1e-6)
        let redirected = CoxeterCamera.Move(from: middle, began: now)
        #expect(redirected.view(to: r, at: now).yaw == middle.yaw)
        #expect(redirected.view(to: r, at: now.addingTimeInterval(1)).yaw == r.yaw)
        let turned = TransformGuideArt.coxeterCamera(op, highlight: .r, turn: 0.5)
        #expect(abs(turned.yaw - r.yaw - 0.5) < 1e-6)
        for camera in [p, middle, r, turned] {
            let size = CGSize(width: 190, height: 156)
            let handle = try #require(TransformGuideArt.handle(op, time: 2.2, turn: 0, size: size,
                                                              point: .zero, coxeterCamera: camera))
            let end = handle.moved(by: CGSize(width: 8, height: 11))
            let screen = handle.projection.pt(end)
            #expect(abs(screen.x - size.width / 2 - 8) < 1e-6)
            #expect(abs(screen.y - size.height / 2 - 11) < 1e-6)
            let comparison = try #require(TransformGuideArt.comparisonHandle(op, initial: op, field: .strength,
                                                turn: 0, size: size, point: end, coxeterCamera: camera))
            #expect(comparison.projection.pt(comparison.point) == screen)
        }
        var edited = op
        edited.axis.z += 0.75
        let rotation = try #require(TransformGuideArt.comparisonHandle(edited, initial: op, field: .axisZ,
                                            turn: 0, size: .zero, point: nil, coxeterCamera: p))
        #expect(abs(rotation.projection.yaw - p.yaw - 0.75) < 1e-6)
        let plate = warpOp(.coxeter, p1: 4, p2: 4)
        let overview = TransformGuideArt.coxeterCamera(plate, highlight: nil, turn: 1.5)
        let overhead = TransformGuideArt.coxeterCamera(plate, highlight: .q, turn: 0, overviewTurn: 1.5)
        #expect(overhead.yaw == overview.yaw && overhead.tilt == .pi / 2)
    }

    @Test("Editing Schläfli orders highlights the wedge and only a number click aims the camera")
    func schlafliCameraEdits() {
        var framing = CoxeterCamera.Framing()
        var turn = 0.37
        var op = warpOp(.coxeter, p1: 4, p2: 3, axis: SIMD3(4, 1, 0))
        let now = Date()
        let later = now.addingTimeInterval(1)
        let overview = framing.camera(op, turn: turn, at: now)
        framing.edit(.q, op: op, turn: turn, at: now)
        op.p2 = 4 // The fourth mirror disappears and the 3D chamber becomes a plate.
        #expect(framing.highlight == .q && framing.facing == nil)
        #expect(framing.camera(op, turn: turn, at: later) == overview)

        framing.view(.q, op: op, turn: &turn, at: now, animated: true)
        #expect(framing.camera(op, turn: turn, at: now) == overview)
        let headOn = TransformGuideArt.coxeterCamera(op, highlight: .q, turn: 0, overviewTurn: 0.37)
        #expect(framing.camera(op, turn: turn, at: later) == headOn)
        turn += 0.5
        let manual = framing.camera(op, turn: turn, at: later)
        framing.edit(.q, op: op, turn: turn, at: later)
        op.p2 = 3
        #expect(framing.camera(op, turn: turn, at: later) == manual)
        framing.view(.q, op: op, turn: &turn, at: later, animated: false)
        #expect(framing.camera(op, turn: turn, at: later) == TransformGuideArt.coxeterCamera(op, highlight: .q, turn: 0))
        framing.view(.q, op: op, turn: &turn, at: later, animated: false)
        #expect(framing.camera(op, turn: turn, at: later) == overview)
        #expect(framing.highlight == nil)

        framing.view(.r, op: op, turn: &turn, at: now, animated: true)
        let during = now.addingTimeInterval(0.2)
        let interrupted = framing.camera(op, turn: turn, at: during)
        framing.edit(nil, op: op, turn: turn, at: during)
        op.axis.x = 0
        #expect(framing.camera(op, turn: turn, at: later) == interrupted)
        #expect(framing.highlight == nil && framing.facing == nil)
    }

    @Test("Only the reference grid interpolates and the displayed blend is applied once")
    func gridAndChamber() {
        for (time, position) in [(0.0, 0.0), (1.65, 0.5), (3.0, 1.0), (5.0, 1.0), (6.35, 0.5), (8.0, 0.0)] {
            #expect(abs(TransformGuideArt.gridProgress(at: time) - position) < 1e-6)
        }
        for kind in [SpaceWarpKind.coxeter, .icosahedralCut] {
            var op = warpOp(kind)
            let full = TransformGuideArt.coxeterProbe(op, time: 2.2)
            #expect(TransformGuideArt.caption(op).contains("7 folds"))
            #expect(TransformGuideArt.caption(op, point: .zero).contains("already"))
            #expect(TransformGuideArt.comparison(op, field: .strength)?.title == "Blend")
            op.strength = 0.4
            let partial = TransformGuideArt.coxeterProbe(op, time: 2.2)
            let expected = full.input + (full.output - full.input) * Double(op.strength)
            #expect(simd_distance(expected, partial.output) < 1e-6)
        }
    }

    @Test("Each Mandelbox slider shows the actual input and output of its operation")
    func mandelboxDetails() throws {
        typealias Stage = TransformGuideArt.MandelboxStage
        let initial = warpOp(.mandelboxStep)
        let edits: [(SpaceWarpField, Float, Stage)] = [
            (.param1, 0.6, .box), (.param2, 0.9, .sphere), (.axisX, 0.25, .sphere),
            (.axisX, 1.75, .sphere), (.strength, -2, .scale), (.strength, 0, .scale), (.strength, 3, .scale)
        ]
        for (field, value, stage) in edits {
            var op = initial
            op[field] = value
            for point in [nil, V(0.2, 0, 0), V(1.7, 0.4, 0.1), V(0, 1.1, -0.8), V.zero, V(8, 0, 0)] {
                let view = try #require(TransformGuideArt.comparisonHandle(op, initial: initial, field: field,
                                                                          turn: 1, size: .zero, point: point))
                let detail = TransformGuideArt.comparison(op, field: field, initial: initial, point: point)?.detail
                guard case .mandelbox(let step) = detail else {
                    Issue.record("Missing Mandelbox detail")
                    continue
                }
                let start = view.point
                let wall = V(repeating: Double(op.p1))
                let box = 2 * simd_clamp(start, -wall, wall) - start
                let outer = Double(op.axis.x), inner = min(Double(op.p2), 0.99 * outer)
                let radius = min(outer, max(inner, simd_length(box)))
                let sphere = box * pow(outer / radius, 2)
                let scaled = sphere * Double(op.strength)
                #expect(step.stage == stage)
                #expect(simd_distance(step.input, [start, box, sphere][stage.rawValue - 1]) < 1e-6)
                #expect(simd_distance(step.output, [box, sphere, scaled][stage.rawValue - 1]) < 1e-6)
                #expect(simd_distance(TransformGuideArt.mandelboxStep(start, op: op), scaled + start) < 1e-6)
            }
        }
    }

    @Test("Sphere inversion swaps half and double radii and fixes the surface")
    func inversionRadii() {
        let op = warpOp(.inversion, p1: 1.5, axis: SIMD3(1, -0.5, 0.25))
        let centre = V(op.axis)
        let surface = V(0.5, -1, 1) // Length 1.5, off the coordinate axes.
        for (start, end) in [(0.5, 2.0), (2.0, 0.5), (1.0, 1.0)] {
            let result = TransformGuideArt.inversion(centre + surface * start, op: op)
            #expect(simd_distance(result, centre + surface * end) < 1e-6)
        }
    }

    @Test("The vortex fades in three dimensions and pinch and bulge fix their centre and rim")
    func localDeformation() {
        let swirl = warpOp(.vortex, strength: -180, p1: 2)
        let x = V(1, 0, 0)
        #expect(simd_distance(TransformGuideArt.vortex(x, op: swirl), V(0, -1, 0)) < 1e-6)
        let above = V(1, 0, 2)
        #expect(TransformGuideArt.vortex(above, op: swirl) == above)
        let centre = V(0.25, -0.5, 1.5)
        for strength: Float in [-0.8, 0.8] {
            let op = warpOp(.pinchBulge, strength: strength, p1: 2, axis: SIMD3<Float>(centre))
            for p in [centre, centre + 2 * x, centre + 3 * x] {
                #expect(TransformGuideArt.pinchBulge(p, op: op) == p)
            }
            let expected = centre + x * (1 - Double(strength) / 4)
            #expect(simd_distance(TransformGuideArt.pinchBulge(centre + x, op: op), expected) < 1e-6)
        }
    }

    @Test("Spiral and helical copies on either side of the seed map back to it")
    func repeatLandmarks() {
        let spiral = warpOp(.spiralRepeat, strength: 90, p1: 2)
        let helix = warpOp(.helicalRepeat, strength: 90, p1: 2, p2: 1)
        for sign in [-1.0, 1.0] {
            let copy = V(0, -sign * 1.25 * pow(2, sign), 0)
            let step = V(0, 2 * sign, -sign)
            #expect(simd_distance(TransformGuideArt.spiralRepeat(copy, op: spiral), V(1.25, 0, 0)) < 1e-6)
            #expect(simd_length(TransformGuideArt.helicalRepeat(step, op: helix)) < 1e-6)
        }
        let straight = warpOp(.helicalRepeat, strength: 0, p1: 2, p2: 0)
        // Exactly halfway up belongs to the higher layer on either side of the origin.
        for y in [-1.0, 1.0] {
            #expect(TransformGuideArt.helicalRepeat(V(0, y, 0), op: straight) == V(0, -1, 0))
        }
    }

    @Test("Julia iterations round to whole steps, keep depth and stop after escaping")
    func juliaOrbit() {
        let p = V(1, 1, 6)
        func result(_ steps: Float) -> V {
            TransformGuideArt.juliaStep(p, op: warpOp(.juliaStep, strength: steps, p1: -1, p2: 0))
        }
        #expect(result(0) == p)
        #expect(result(1.49) == V(-1, 2, 6))
        #expect(result(1.5) == V(-4, -4, 6))
        #expect(result(7) == result(2))
        // Past the slider's limit the count stays at sixteen.
        let origin = warpOp(.juliaStep, strength: 40, p1: 0, p2: 0)
        #expect(TransformGuideArt.juliaOrbit(V(0.5, 0, 0), op: origin).points.count == 17)
        let square = warpOp(.juliaStep, strength: 7, p1: 0, p2: 0)
        #expect(TransformGuideArt.juliaStep(V(4, 0, 0), op: square) == V(16, 0, 0))
    }

    @Test("The Julia trail ends at the plotted result, and opposite starts share it")
    func juliaTrail() {
        let op = warpOp(.juliaStep, strength: 5)
        let start = TransformGuideArt.juliaExample
        for p in [start, -start, V(1.4, 1.1, 0.3), V.zero] {
            let orbit = TransformGuideArt.juliaOrbit(p, op: op)
            #expect(orbit.points.first == p)
            #expect(orbit.points.last == TransformGuideArt.juliaStep(p, op: op))
            #expect(orbit.escaped == (orbit.points.count < 6))
        }
        let near = TransformGuideArt.juliaOrbit(start, op: op).points
        let far = TransformGuideArt.juliaOrbit(-start, op: op).points
        #expect(near.count == 6 && Array(near.dropFirst()) == Array(far.dropFirst()))
        // (1.4, 1.1) passes radius 4 on its second step and takes no third.
        let escape = TransformGuideArt.juliaOrbit(V(1.4, 1.1, 0.3), op: op)
        #expect(escape.escaped && escape.points.count == 3)
        #expect(TransformGuideArt.caption(op, point: V(1.4, 1.1, 0.3)) != TransformGuideArt.caption(op))
        for field in [SpaceWarpField.strength, .param1, .param2] {
            #expect(TransformGuideArt.comparison(op, field: field) != nil)
        }
    }

    @Test("The same input distinguishes sign changes, offsets and sorting")
    func coordinateFolds() {
        let p = V(-0.4, -0.85, -0.2)
        for (kind, result) in [(SpaceWarpKind.mirror, V(0.4, 0.85, 0.2)),
                               (.offsetFold, V(0.1, 0.85, 0.2)),
                               (.mengerFold, V(0.85, 0.4, 0.2))] {
            let end = TransformGuideArt.coordinateFold(p, op: warpOp(kind))
            #expect(simd_distance(end, result) < 1e-6)
            let half = TransformGuideArt.coordinateFold(p, op: warpOp(kind, strength: 0.5))
            #expect(simd_distance(half, (p + result) / 2) < 1e-6)
        }
    }

    @Test("Radial repeats map to the nearest shell distance or the base band")
    func radialRepeats() {
        for phase: Float in [0, 0.25, 0.6, 1] {
            let shells = warpOp(.shells, p1: 2, p2: phase)
            let scales = warpOp(.scaleRepeat, p1: 2, p2: phase)
            for r in [0.6, 1.3, 2.35, 4.7] {
                let distance = TransformGuideArt.repeatRadius(r, op: shells)
                let scaled = TransformGuideArt.repeatRadius(r, op: scales)
                #expect((0...1).contains(distance))
                #expect((1..<2).contains(scaled))
                #expect(abs(distance - TransformGuideArt.repeatRadius(r + 2, op: shells)) < 1e-6)
                #expect(abs(scaled - TransformGuideArt.repeatRadius(r * 2, op: scales)) < 1e-6)
                // The kept band begins at the initial radius.
                var smaller = scales
                smaller.axis.x = 0.7
                let kept = TransformGuideArt.repeatRadius(r, op: smaller) / Double(smaller.axis.x)
                #expect(kept > 1 - 1e-9 && kept < 2 + 1e-9)
            }
        }
    }

    @Test("Dense repeat comparisons reach the fixed sample after large slider edits")
    func denseRings() throws {
        let shells = warpOp(.shells, p1: 0.1)
        let scales = warpOp(.scaleRepeat, p1: 1.1)
        for op in [shells, scales] {
            let rings = TransformGuideArt.repeatRings(op, extent: 13, scale: 4)
            let outer = try #require(rings.last)
            #expect(outer > 9.4 && outer <= 13)
            for (a, b) in zip(rings, rings.dropFirst()) {
                #expect((b - a) * 4 >= 2.999)
            }
            for radius in rings {
                let index = op.kind == .shells ? radius / Double(op.p1) : log(radius) / log(Double(op.p1))
                #expect(abs(index - index.rounded()) < 1e-6)
            }
        }
    }

    @Test("Kaleidoscope stays continuous across wedge edges and the angle wrap")
    func kaleidoscopeSeams() {
        // The fold has a unit distance bound. Two nearby samples must
        // remain at least as close after reflection, even at partial blend.
        for op in [warpOp(.kaleidoscope, strength: 0.29011193, p1: 9.705894),
                   warpOp(.kaleidoscope, strength: 1, p1: 7, p2: -38)] {
            let count = Int(op.p1.rounded())
            let rotation = Double(op.p2) * .pi / 180
            func point(_ angle: Double) -> V { V(cos(angle), 0.9, sin(angle)) }
            for i in -count...count {
                let angle = rotation + Double(i) * .pi / Double(count)
                let a = point(angle - 1e-5), b = point(angle + 1e-5)
                let left = TransformGuideArt.kaleidoscope(a, op: op)
                let right = TransformGuideArt.kaleidoscope(b, op: op)
                #expect(simd_distance(left, right) <= simd_distance(a, b) + 1e-8)
            }
        }
    }

    @Test("Probe endpoints match the packed operation in Metal",
          .enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func metalParity() throws {
        var ops = [SpaceWarpOp]()
        var inputs = [SIMD3<Float>]()
        var expected = [SIMD3<Float>]()
        var divisors = [Int: Float]()
        func sample(_ op: SpaceWarpOpValue, _ input: V, _ output: V, divisor: Float? = nil) {
            if let divisor { divisors[inputs.count] = divisor }
            ops.append(cSpaceWarpStack(from: [op]).ops.0)
            inputs.append(SIMD3<Float>(input))
            expected.append(SIMD3<Float>(output))
        }

        // Both sides of the Box Frame's +Z seam must fold to the same
        // wedge edge. The two points on the spine are fixed.
        let fold = warpOp(.kaleidoscope, strength: 0.29011193, p1: 9.705894)
        for p in [V(-1e-6, 0.9, 1.2), V(1e-6, 0.9, 1.2), .zero, V(0, 1, 0)] {
            sample(fold, p, TransformGuideArt.kaleidoscope(p, op: fold), divisor: 1)
        }
        for op in [warpOp(.kaleidoscope),
                   warpOp(.kaleidoscope, strength: 0.375, p1: 7, p2: -38, axis: SIMD3(0.35, 0.75, 0.4)),
                   warpOp(.kaleidoscope, p1: 9, p2: 33, axis: SIMD3(0, -1, 0)),
                   warpOp(.kaleidoscope, p1: 1_000_000)] {
            for p in [V(0.8256, 0.2752, -0.1581), V(-0.45, 0.7, -0.28)] {
                sample(op, p, TransformGuideArt.kaleidoscope(p, op: op))
            }
        }
        for op in [warpOp(.inversion),
                   warpOp(.inversion, p1: 2.5, axis: SIMD3(1.25, -0.5, 0.25)),
                   warpOp(.inversion, strength: 0.375, p1: 0.5, axis: SIMD3(-0.75, 1, 1.5)),
                   warpOp(.inversion, strength: 2, p1: 0.01)] {
            let radius = max(Double(op.p1), 0.05)
            // Include the centre and both extremes of Metal’s [0.05, 20] scale clamp.
            for multiple in [0.0, 0.1, 0.5, 1.0, 2.0, 8.0] {
                let p = V(op.axis) + V(1, -2, 2) * (radius * multiple / 3)
                sample(op, p, TransformGuideArt.inversion(p, op: op))
            }
        }
        let initial = warpOp(.inversion, axis: SIMD3(0.25, -0.5, 0.75))
        for field in [SpaceWarpField.axisX, .axisY, .axisZ, .param1] {
            var op = initial
            op[field] = 1.25
            let slice = TransformGuideArt.InversionSlice(op, initial: initial, field: field)
            for point in [V.zero, V(-1.25, 0.75, 0), V(1.1, 0.05, 0)] {
                sample(op, slice.world(point), slice.world(slice.mapped(point)))
            }
        }
        for op in [warpOp(.mirror), warpOp(.mirror, strength: 0.75, axis: SIMD3(0, 1, 0.5)),
                   warpOp(.offsetFold), warpOp(.offsetFold, strength: 0.25, axis: SIMD3(1, -1.5, 0.5)),
                   warpOp(.mengerFold), warpOp(.mengerFold, strength: 0.5)] {
            let p = V(-0.4, -0.85, -0.2)
            sample(op, p, TransformGuideArt.coordinateFold(p, op: op))
        }
        for height in [-2.1, -0.4, 0, 0.3, 0.7, 2] {
            let p = V(0.2, height, -0.3)
            for fold: Float in [0.25, 0.5, 1] {
                let plane = warpOp(.planeFold, strength: fold, p1: 0.3, axis: SIMD3(0, 0.4, 0))
                sample(plane, p, V(p.x, TransformGuideArt.foldedHeight(height, op: plane), p.z))
            }
            let bend = warpOp(.bend, strength: 1.7)
            let row = TransformGuideArt.bendSlice(height, along: 1.2, strength: Double(bend.strength))
            sample(bend, V(height, 1.2, 0), V(row.x, row.y, 0))
            let move = warpOp(.translate, strength: 0.6, axis: SIMD3(-2, 1, 0.4))
            sample(move, p, p + TransformGuideArt.components(move))
        }
        for op in [warpOp(.shells), warpOp(.shells, strength: 0.25, p1: 1.5, p2: 0.9),
                   warpOp(.scaleRepeat), warpOp(.scaleRepeat, strength: 0.5, p1: 1.3, p2: 0.35),
                   warpOp(.scaleRepeat, p1: 1.7, p2: 0.35, axis: SIMD3(0.4, 1, 0))] {
            for radius in [0.6, 2.35, 3.525] {
                let ray = V(0.8, 0.6, 0)
                sample(op, ray * radius, ray * TransformGuideArt.repeatRadius(radius, op: op))
            }
        }
        // A repeat one quarter the size of the view at 65,536× still
        // spans many pixels. Both transforms should map it to the seed.
        for kind in [SpaceWarpKind.scaleRepeat, .spiralRepeat] {
            let op = warpOp(kind, strength: kind == .scaleRepeat ? 1 : 0, p1: 2)
            sample(op, V(1.25 / 262_144, 0, 0), V(1.25, 0, 0))
        }
        for scale: Float in [-1.5, 0, 3] {
            let op = warpOp(.mandelboxStep, strength: scale)
            for p in [V(1.5, 0, 0), V(0.25, 0, 0), V(0.6, 0, 0.2), V(1.6, 0.95, 0)] {
                sample(op, p, TransformGuideArt.mandelboxStep(p, op: op))
            }
        }
        // Cross the box walls, core, fixed sphere and both signs of scale
        // with complete rows and columns from the illustrated slice.
        for op in [warpOp(.mandelboxStep, strength: -2, p1: 0.62, p2: 0.8),
                   warpOp(.mandelboxStep, strength: 1.9, axis: SIMD3(1.45, 0, 0)),
                   warpOp(.mandelboxStep, p2: 1, axis: SIMD3(0.25, 0, 0))] {
            for i in -4...4 {
                for j in -4...4 {
                    let p = V(Double(i) * 0.475, Double(j) * 0.475, 0.1)
                    sample(op, p, TransformGuideArt.mandelboxStep(p, op: op))
                }
            }
        }
        for core: Float in [0.1, 0.5, 0.9] {
            let op = warpOp(.compressionShells, strength: 1.5, axis: SIMD3(core, 0, 0))
            for radius in [0.293, 0.382, 0.618, 0.8, 1.0, 1.06, 1.08] {
                let p = V(radius, 0, 0)
                sample(op, p, TransformGuideArt.compressionShells(p, op: op))
            }
        }
        for op in [warpOp(.icosahedralCut, strength: 0.5),
                   warpOp(.coxeter, strength: 0.5, p1: 4, p2: 4),
                   warpOp(.coxeter, strength: 0.3, p1: 7, p2: 3, axis: SIMD3(0, 2, -1.2)),
                   warpOp(.coxeter, p1: 4, p2: 3, axis: SIMD3(4, 0.5, 0)),
                   warpOp(.coxeter, p1: 4, p2: 3, axis: SIMD3(5, 2, 0.55))] {
            for i in -3...3 {
                for j in -3...3 {
                    let p = V(Double(i) * 0.1, Double(j) * 0.1, 0.12)
                    let probe = TransformGuideArt.coxeterProbe(op, time: 2.2, point: p)
                    sample(op, probe.input, probe.output)
                }
            }
            for time in [2.2, 7.8, 11, 17] {
                let probe = TransformGuideArt.coxeterProbe(op, time: time)
                sample(op, probe.input, probe.output)
            }
        }

        // Compare both the plotted endpoint and the local distance divisor
        // at landmarks with known stretch, including zero-turn repeats.
        let swirl = warpOp(.vortex, strength: -180, p1: 2)
        let equator = V(1, 0, 0)
        let shear = 0.75 * Float.pi
        sample(swirl, equator, TransformGuideArt.vortex(equator, op: swirl),
               divisor: 0.5 * (shear + sqrt(shear * shear + 4)))
        let tilted = warpOp(.vortex, strength: 240, p1: 1.5, axis: SIMD3(-0.25, 0.7, 0.8))
        for p in [V.zero, V(0.7, 0.2, -0.3), V(-0.1, 0.2, 1.6)] {
            sample(tilted, p, TransformGuideArt.vortex(p, op: tilted))
        }
        for strength: Float in [-0.8, 0.8] {
            let op = warpOp(.pinchBulge, strength: strength, p1: 2, axis: SIMD3(1, -0.25, 0.5))
            let centre = V(op.axis)
            for p in [centre, centre + V(0.4, -0.2, 0.1), centre + V(2, 0, 0)] {
                sample(op, p, TransformGuideArt.pinchBulge(p, op: op))
            }
            let p = centre + equator
            sample(op, p, TransformGuideArt.pinchBulge(p, op: op), divisor: 1.2)
        }
        for turn: Float in [-90, 0, 90] {
            let spiral = warpOp(.spiralRepeat, strength: turn, p1: 2)
            let bands: [(Double, Float)] = [(0, 1), (0.6, 2), (1.2, 1), (2.4, 0.5)]
            for (radius, factor) in bands {
                let p = V(radius, 0, 0)
                sample(spiral, p, TransformGuideArt.spiralRepeat(p, op: spiral), divisor: factor)
            }
            let phased = warpOp(.spiralRepeat, strength: turn, p1: 1.6, p2: 0.25, axis: SIMD3(-1, 1, 0))
            let ray = V(-0.35, 0.7, 0.9)
            sample(phased, ray, TransformGuideArt.spiralRepeat(ray, op: phased))
            var smaller = phased
            smaller.p3 = 0.4
            sample(smaller, ray, TransformGuideArt.spiralRepeat(ray, op: smaller))
            let helix = warpOp(.helicalRepeat, strength: turn, p1: 2, p2: 0.75)
            for y in [-4.5, -1, -0.75, 1, 2.5] {
                let p = V(0.03, y, -0.65)
                sample(helix, p, TransformGuideArt.helicalRepeat(p, op: helix), divisor: 1)
            }
        }
        for count: Float in [1, 1.5, 7] {
            let op = warpOp(.juliaStep, strength: count, p1: -1, p2: 0)
            for p in [V.zero, V(1, 1, 6), V(4, 0, 0), V(-4.1, 0, 1)] {
                sample(op, p, TransformGuideArt.juliaStep(p, op: op))
            }
        }
        let julia = warpOp(.juliaStep, strength: 7, p1: 0, p2: 0)
        let orbits: [(V, Float)] = [(.zero, 1), (V(1, 0, 0), 128), (V(4, 0, 1), 8), (V(5, 0, 1), 1)]
        for (p, factor) in orbits {
            sample(julia, p, TransformGuideArt.juliaStep(p, op: julia), divisor: factor)
        }
        let offset = warpOp(.juliaStep, strength: 4)
        let initialPoint = V(0.3, 0.15, -0.4)
        sample(offset, initialPoint, TransformGuideArt.juliaStep(initialPoint, op: offset))

        // Ring Wrap and 4D Rotate stretch space unevenly. Besides the endpoint,
        // check below that no pair of samples ends up farther apart than the
        // divisor promises, which is what stops a ray jumping over a surface.
        let ring = warpOp(.ringWrap, strength: 2, p1: 6)
        let chord = Float(sin(Double.pi / 6) / (Double.pi / 6))
        sample(ring, V(2, 0.5, 0), V(0, 0.5, 0), divisor: Float(2).squareRoot() / chord)
        sample(ring, V(0, 0, 9), TransformGuideArt.ringWrap(V(0, 0, 9), op: ring), divisor: 1)
        let still = warpOp(.rotate4D, strength: 60, p1: 1.5)
        sample(still, V(1.5, 0, 0), V(1.5, 0, 0), divisor: 2)
        let swapped = warpOp(.rotate4D, strength: 180, p1: 2)
        sample(swapped, V(0.5, 0, 0), V(8, 0, 0))
        let fullTurn = warpOp(.rotate4D, strength: 360, p1: 2)
        sample(fullTurn, V(0.4, -0.7, 1.1), V(0.4, -0.7, 1.1))
        var bounded: [(op: SpaceWarpOpValue, range: Range<Int>)] = []
        for op in [ring, warpOp(.ringWrap, strength: 1.5, p1: 1, axis: SIMD3(0.4, -0.6, 0.5)),
                   warpOp(.ringWrap, strength: 1, p1: 12, axis: SIMD3(0, -1, 0)),
                   still, swapped, warpOp(.rotate4D, strength: -110, p1: 0.8, axis: SIMD3(0.4, -0.6, 0.5))] {
            let start = inputs.count
            for i in 0..<160 {
                // A spiral over spheres from well inside to far outside.
                let height = 1 - 2 * (Double(i) + 0.5) / 160, angle = Double(i) * 2.399963
                let across = sqrt(1 - height * height)
                let p = V(across * cos(angle), height, across * sin(angle)) * (0.3 * pow(1.6, Double(i % 8)))
                sample(op, p, op.kind == .ringWrap ? TransformGuideArt.ringWrap(p, op: op)
                       : TransformGuideArt.rotate4D(p, op: op))
            }
            bounded.append((op, start..<inputs.count))
        }

        // Compile the app's ABI and warp functions without building the entire
        // fragment renderer. A single-operation guide starts with p₀ = p.
        let shader = try CustomShaderCompiler.synthesizeSource(fractal: nil, spaceWarp: nil, profile: .fragment)
        let formulas = try #require(shader.range(of: "namespace BundledFormulas {"))
        let start = try #require(shader.range(of: "FORCE_INLINE float3 warpAxisNorm"))
        let end = try #require(shader.range(of: "FORCE_INLINE bool isBoxSphereScaleGroup"))
        let source = """
        \(shader[..<formulas.lowerBound])
        \(shader[start.lowerBound..<end.lowerBound])
        kernel void checkGuide(device const SpaceWarpOp *ops [[buffer(0)]],
                                 device const float3 *input [[buffer(1)]],
                                 device float4 *output [[buffer(2)]], uint i [[thread_position_in_grid]]) {
            float3 p = input[i];
            SpaceTransform result = transformWarpOp({p, 1.0f}, p, 1.0f, ops[i]);
            output[i] = float4(result.point, result.deScale);
        }
        """
        let device = try #require(MTLCreateSystemDefaultDevice())
        let library = try device.makeLibrary(source: source, options: nil)
        let function = try library.makeFunction(name: "checkGuide", constantValues: MTLFunctionConstantValues())
        let pipeline = try device.makeComputePipelineState(function: function)
        let output = try #require(device.makeBuffer(length: inputs.count * MemoryLayout<SIMD4<Float>>.stride,
                                                    options: .storageModeShared))
        let queue = try #require(device.makeCommandQueue())
        let command = try #require(queue.makeCommandBuffer())
        let encoder = try #require(command.makeComputeCommandEncoder())
        encoder.setComputePipelineState(pipeline)
        // The extended sweep exceeds the 4 KB inline argument limit.
        let operations = try #require(ops.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) })
        let points = try #require(inputs.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) })
        encoder.setBuffer(operations, offset: 0, index: 0)
        encoder.setBuffer(points, offset: 0, index: 1)
        encoder.setBuffer(output, offset: 0, index: 2)
        encoder.dispatchThreads(.init(width: inputs.count, height: 1, depth: 1),
                                threadsPerThreadgroup: .init(width: pipeline.threadExecutionWidth, height: 1, depth: 1))
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        try #require(command.status == .completed)
        let actual = output.contents().bindMemory(to: SIMD4<Float>.self, capacity: inputs.count)
        for i in inputs.indices {
            let combined = actual[i]
            let point = SIMD3(combined.x, combined.y, combined.z)
            #expect(simd_distance(expected[i], point) < 2e-4,
                    "Transform \(ops[i].type) at \(inputs[i]) showed \(expected[i]), Metal returned \(point)")
            #expect(combined.w.isFinite && combined.w > 0)
            if let divisor = divisors[i] {
                #expect(abs(combined.w - divisor) < 2e-4, "Transform \(ops[i].type) at \(inputs[i])")
            }
        }
        for (op, range) in bounded {
            let axis = spaceWarpUnitAxis(op.axis, for: op.kind)
            let cell = 2 * Float.pi / max(op.p1.rounded(), 1)
            var worst: Float = 0
            for i in range {
                for j in range where i != j {
                    let moved = simd_distance(expected[i], expected[j])
                    if op.kind == .ringWrap {
                        // The divisor covers surfaces at least half a radius from
                        // the axis within one cell. Neighbouring cells repeat without
                        // mirroring, so points on either side of a seam map far apart.
                        let heights = SIMD2(simd_dot(inputs[i], axis), simd_dot(inputs[j], axis))
                        let a = inputs[i] - axis * heights.x, b = inputs[j] - axis * heights.y
                        let levers = SIMD2(simd_length(a), simd_length(b))
                        let turn = acos(min(1, max(-1, simd_dot(a, b) / (levers.x * levers.y))))
                        let across = simd_length_squared(SIMD2(levers.x - levers.y, heights.x - heights.y))
                        let arc = sqrt(max(0, moved * moved - across)) / op.strength
                        guard levers.y >= op.strength / 2, turn <= cell, abs(arc - turn) < 0.01 else { continue }
                    } else {
                        // The divisor covers shapes that come within a radius of
                        // the centre and end inside kRotate4DContent radii.
                        guard moved <= simd_length(expected[i]) + op.p1,
                              simd_length(expected[j]) <= 12 * op.p1 else { continue }
                    }
                    worst = max(worst, moved / simd_distance(inputs[i], inputs[j]) / actual[i].w)
                }
            }
            #expect(worst > 0.2 && worst < 1.001, "Transform \(op.type) can overstep by \(worst)")
        }
    }
}
