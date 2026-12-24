import SwiftUI
import Testing
@testable import Threshold

@Suite("Slider zoom drag")
struct SliderZoomDragTests {
    @Test("The sensitivity cue requires an enabled gesture and room to zoom")
    func sensitivityEligibility() {
        #expect(!SliderZoomDrag.supportsZoom(enabled: false, span: 1, step: nil, canExtend: true))
        #expect(SliderZoomDrag.supportsZoom(enabled: true, span: 1, step: nil, canExtend: true))
        #expect(!SliderZoomDrag.supportsZoom(enabled: true, span: 1, step: nil, canExtend: false))
        #expect(!SliderZoomDrag.supportsZoom(enabled: true, span: 2, step: 1, canExtend: false))
        #expect(!SliderZoomDrag.supportsZoom(enabled: true, span: 9, step: 1, canExtend: true))
        #expect(!SliderZoomDrag.supportsZoom(enabled: true, span: 1, step: 0.01, canExtend: true))
    }

    @Test("Transform blend limits match the shader and preserve open strengths")
    func transformStrengthLimits() {
        let blends: Set<SpaceWarpKind> = [
            .mirror, .boxFold, .sphereFold, .inversion, .kaleidoscope, .circle, .shells,
            .scaleRepeat, .coxeter, .planeFold, .mengerFold, .tiling, .offsetFold,
            .icosahedralCut, .translate
        ]
        for kind in SpaceWarpKind.allCases {
            #expect(kind.mixesByStrength == blends.contains(kind))
            if blends.contains(kind) {
                #expect(kind.strengthRange == 0...1)
                #expect(kind.sliderStrength(2) == 1)
                #expect(kind.sliderStrength(-1) == 0)
            }
        }
        #expect(SpaceWarpKind.scale.sliderStrength(-4) == -4)
        #expect(SpaceWarpKind.ripple.sliderStrength(3) == 3)
        #expect(SpaceWarpKind.juliaStep.sliderStrength(16.8) == 16)
        #expect(SpaceWarpKind.juliaStep.sliderStrength(3.6) == 4)
        #expect(SpaceWarpKind.kaleidoscope.isDiscreteParameter(1))
        #expect(!SpaceWarpKind.kaleidoscope.isDiscreteParameter(2))
    }

    @Test("Transform sliders respect one-sided and dependent limits")
    func transformParameterLimits() throws {
        #expect(SpaceWarpKind.twist.sliderStrength(-1) == 0)
        var sphere = SpaceWarpOpValue(kind: .sphereFold)
        sphere.p1 = 2
        let outer = try #require(sphere.kind.params.first { $0.slot == 2 })
        #expect(sphere.parameterSliderRange(outer).lowerBound == 2.01)
        #expect(sphere.sliderParameter(8, spec: outer) == 8)
        var box = SpaceWarpOpValue(kind: .mandelboxStep)
        box.axis.x = 2
        let inner = try #require(box.kind.params.first { $0.slot == 2 })
        #expect(box.sliderParameter(5, spec: inner) == 1.98)
        let shells = SpaceWarpOpValue(kind: .compressionShells)
        let core = try #require(shells.kind.params.first { $0.slot == 3 })
        #expect(shells.sliderParameter(1, spec: core) == 0.95)
    }

    private let width: CGFloat = 200
    private let unit: ClosedRange<Double> = 0...1

    private func makeDrag(value: Double = 0.5, window: ClosedRange<Double>? = nil,
                          limit: ClosedRange<Double>? = nil,
                          allowsZoom: Bool = true, at x: CGFloat = 100) -> SliderZoomDrag {
        SliderZoomDrag(value: value, full: unit, window: window, limit: limit, allowsZoom: allowsZoom,
                       grabbedAt: CGPoint(x: x, y: 0), trackWidth: width)
    }

    /// Moves in 1-point steps so the dead zone and trend see realistic samples.
    private func sweep(_ drag: inout SliderZoomDrag, from start: CGPoint, to end: CGPoint) {
        let steps = max(1, Int(max(abs(end.x - start.x), abs(end.y - start.y)).rounded()))
        for index in 1...steps {
            let t = CGFloat(index) / CGFloat(steps)
            drag.update(to: CGPoint(x: start.x + (end.x - start.x) * t,
                                    y: start.y + (end.y - start.y) * t),
                        trackWidth: width)
        }
    }

    private func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-6 }

    @Test("The render scale notch follows 50% of the budget, including thumb insets")
    func renderScaleNotch() {
        let rect = CGRect(x: 0, y: 0, width: 222, height: 24)
        let scale = Double(QualityConfig.halfResolutionScale)
        let full = Double(QualityConfig.minimumResolutionScale)...Double(QualityConfig.maximumResolutionScale)
        let ticks = SliderZoomTicks(full: full, window: full, inset: 11, notch: scale)
        let expected = 11 + 200 * (scale - full.lowerBound) / (full.upperBound - full.lowerBound)
        #expect(abs(ticks.path(in: rect).boundingRect.midX - expected) < 0.01)
        #expect(SliderZoomTicks(full: full, window: full).path(in: rect).isEmpty)
        let zoomed = (scale - 0.1)...(scale + 0.1)
        let marker = SliderZoomTicks(full: full, window: zoomed, inset: 11, notch: scale)
        #expect(marker.path(in: rect).contains(CGPoint(x: 111, y: 18.5)))
    }

    @Test("A grab on the thumb holds the value; a grab elsewhere jumps to it")
    func grab() {
        #expect(makeDrag(at: 105).value == 0.5)
        #expect(close(makeDrag(at: 160).value, 0.8))
    }

    @Test("Nothing moves inside the dead zone")
    func deadZone() {
        var drag = makeDrag()
        sweep(&drag, from: CGPoint(x: 100, y: 0), to: CGPoint(x: 107, y: 0))
        #expect(!drag.isTracking)
        #expect(drag.value == 0.5)
    }

    @Test("Past the dead zone the thumb follows the pointer 1:1")
    func follows() {
        var drag = makeDrag()
        sweep(&drag, from: CGPoint(x: 100, y: 0), to: CGPoint(x: 108, y: 0))
        #expect(drag.isTracking)
        let before = drag.value
        #expect(abs(before - 0.5) < 0.01)
        sweep(&drag, from: CGPoint(x: 108, y: 0), to: CGPoint(x: 148, y: 0))
        #expect(close(drag.value - before, 0.2))
        #expect(!drag.isZoomed)
    }

    @Test("Lifting zooms the track in around the thumb without moving the value")
    func lift() {
        var drag = makeDrag()
        sweep(&drag, from: CGPoint(x: 100, y: 0), to: CGPoint(x: 100, y: -72))
        #expect(close(drag.zoom, 2))
        #expect(drag.value == 0.5)
        #expect(close(drag.window.lowerBound, 0.25))
        #expect(close(drag.window.upperBound, 0.75))
    }

    @Test("Zoomed in, the same sweep covers proportionally less of the range")
    func zoomedTravel() {
        var drag = makeDrag()
        sweep(&drag, from: CGPoint(x: 100, y: 0), to: CGPoint(x: 100, y: -72))
        sweep(&drag, from: CGPoint(x: 100, y: -72), to: CGPoint(x: 120, y: -72))
        let before = drag.value
        sweep(&drag, from: CGPoint(x: 120, y: -72), to: CGPoint(x: 160, y: -72))
        #expect(close(drag.value - before, 0.1))
    }

    @Test("The zoom carries into the next drag, and lowering returns to full range")
    func sticksAndZoomsOut() {
        var drag = makeDrag(window: 0.25...0.75)
        #expect(close(drag.zoom, 2))
        sweep(&drag, from: CGPoint(x: 100, y: 0), to: CGPoint(x: 100, y: 20))
        #expect(close(drag.zoom, 2))
        sweep(&drag, from: CGPoint(x: 100, y: 20), to: CGPoint(x: 100, y: 72))
        #expect(!drag.isZoomed)
        #expect(drag.window == unit)
        #expect(drag.value == 0.5)
    }

    @Test("Pushing past the end of a zoomed track pans it")
    func pushPan() {
        var drag = makeDrag(window: 0.25...0.75)
        sweep(&drag, from: CGPoint(x: 100, y: 0), to: CGPoint(x: 260, y: 0))
        #expect(close(drag.window.upperBound, 0.88))
        #expect(close(drag.value, 0.88))
        #expect(close(drag.zoom, 2))
    }

    @Test("Zoom is off while the whole range must show")
    func zoomSuspended() {
        var drag = makeDrag(window: 0.25...0.75, limit: -2...2, allowsZoom: false)
        #expect(drag.window == unit)
        sweep(&drag, from: CGPoint(x: 100, y: 0), to: CGPoint(x: 100, y: -120))
        #expect(!drag.isZoomed)
        sweep(&drag, from: CGPoint(x: 100, y: -120), to: CGPoint(x: 250, y: -120))
        #expect(drag.window == unit)
        #expect(drag.value == 1)
    }

    @Test("A stepped slider keeps at least eight steps across the track")
    func steppedLimit() {
        let drag = SliderZoomDrag(value: 5, full: 0...10, step: 1,
                                  grabbedAt: CGPoint(x: 100, y: 0), trackWidth: width)
        #expect(drag.maximumZoom == 1.25)
    }

    @Test("A stored zoom moves along to contain a value changed elsewhere")
    func fittedWindow() {
        let moved = SliderZoomDrag.fittedWindow(0.25...0.5, in: unit, containing: 0.9)
        #expect(close(moved.lowerBound, 0.65))
        #expect(close(moved.upperBound, 0.9))
        #expect(SliderZoomDrag.fittedWindow(nil, in: unit, containing: 0.9) == unit)
    }

    @Test("Lowering widens creative tracks to 4× without moving the value")
    func lowerWidensRange() {
        var drag = makeDrag(limit: -100...100)
        sweep(&drag, from: CGPoint(x: 100, y: 0), to: CGPoint(x: 100, y: 240))
        #expect(drag.isZoomed)
        #expect(close(drag.window.lowerBound, -1.5))
        #expect(close(drag.window.upperBound, 2.5))
        #expect(drag.value == 0.5)
        #expect(drag.minimumZoom == 0.25)
        sweep(&drag, from: CGPoint(x: 100, y: 240), to: CGPoint(x: 180, y: 240))
        #expect(drag.value > 1)
    }

    @Test("A single movement and a slow drag consume the same dead zone")
    func eventRateIndependence() {
        var fast = makeDrag(window: 0.25...0.75)
        var slow = fast
        let destination = CGPoint(x: 144, y: 0)
        fast.update(to: destination, trackWidth: width)
        sweep(&slow, from: CGPoint(x: 100, y: 0), to: destination)
        #expect(close(fast.value, slow.value))
        #expect(fast.window == slow.window)
    }

    @Test("A hard-limited slider does not zoom out past its range")
    func hardLimitStaysAtOne() {
        var drag = makeDrag()
        sweep(&drag, from: CGPoint(x: 100, y: 0), to: CGPoint(x: 100, y: 120))
        #expect(!drag.isZoomed)
        #expect(drag.window == unit)
    }

    @Test("Coming back near 1x snaps exactly to the slider's range")
    func snapsToOne() {
        var drag = makeDrag(window: 0.4...0.6, limit: -100...100)
        #expect(close(drag.zoom, 5))
        sweep(&drag, from: CGPoint(x: 100, y: 0), to: CGPoint(x: 100, y: 120))
        #expect(drag.window == unit)
        #expect(!drag.isZoomed)
        #expect(drag.value == 0.5)
    }

    @Test("A value beyond the range grows the track to take it in")
    func growsToValue() {
        let window = SliderZoomDrag.fittedWindow(nil, in: unit, limit: -100...100, containing: 3)
        #expect(window == 0...3)
        #expect(SliderZoomDrag.fittedWindow(nil, in: unit, limit: -100...100, containing: 20) == 16...20)
        #expect(SliderZoomDrag.fittedWindow(nil, in: unit, limit: -100...100, containing: -20) == -20 ... -16)
    }

    @Test("Zoomed-out readouts read as fractions")
    func labels() {
        let english = Locale(identifier: "en_CA")
        #expect(SliderZoomDrag.label(for: 4, locale: english) == "4.0\u{00D7}")
        #expect(SliderZoomDrag.label(for: 0.25, locale: english) == "1/4.0\u{00D7}")
        #expect(SliderZoomDrag.label(for: 1.0 / 1024, locale: english) == "1/1,024\u{00D7}")
        #expect(SliderZoomDrag.label(for: 0.25, locale: Locale(identifier: "fr_CA")) == "1/4,0\u{00D7}")
    }

    @Test("Only safety-limited controls and whole-number formula params keep a hard range")
    func pipelineLimits() {
        let open = ParameterRangeOverrides.clampRange(for: "test.unlimited", default: 0...1)
        #expect(open.upperBound >= 1_000_000)
        #expect(open.lowerBound <= -1_000_000)
        let steps = ControlCatalog.maxRaySteps
        #expect(ParameterRangeOverrides.clampRange(for: steps.id, default: steps.range) == steps.range)
        #expect(ParameterRangeOverrides.clampRange(forFormula: "f", default: 1...8, step: 1) == 1...8)
        #expect(ParameterRangeOverrides.clampRange(forFormula: "f", default: 0...1, step: 0.01).upperBound >= 1_000_000)
    }
}
