#if os(macOS)
import Foundation
import Metal
import simd
import Testing
@testable import Threshold

/// Peripheral Detail: the packing's arithmetic, and the whole upscale frame
/// drawn with it on the Mac GPU against the direct render.
@Suite("Foveated periphery", .serialized)
struct FoveatedPeripheryTests {
    typealias Axis = FoveatedUpscale.AxisPacking
    typealias Size = FoveatedUpscale.Size

    @Test("Packing is exact in the clear zone, invertible, never thinner than the edge density, and bounded wherever the fovea is")
    func axisArithmetic() {
        for extent in [640, 961, 1888] {
            for density in [0.5, 0.33] {
                let bound = Axis.largestPackedExtent(extent: extent, edgeDensity: density)
                #expect(bound < extent)
                for centre in stride(from: 0.0, through: Double(extent), by: Double(extent) / 7) {
                    let axis = Axis(extent: extent, centre: centre, edgeDensity: density)
                    #expect(axis.packedExtent.rounded(.up) <= Double(bound))
                    #expect(axis.packed(0) >= 0 && axis.packed(0) < 1)
                    #expect(axis.packed(Double(extent)) == axis.packedExtent)
                    var previous = axis.packed(0)
                    for p in 1...extent {
                        let v = axis.packed(Double(p))
                        #expect(v - previous <= 1 + 1e-9 && v - previous >= density - 1e-9)
                        previous = v
                        #expect(abs(axis.physical(v) - Double(p)) < 1e-6)
                        if abs(Double(p) - axis.centre) <= axis.clear {
                            #expect(v - Double(p) == axis.origin - axis.centre)
                        }
                    }
                }
            }
        }
    }

    @Test("The fovea is found where the map is densest")
    func fovea() async throws {
        guard let rig = try await FoveatedUpscaleTests.rig(.rgba16Float) else { return }
        for at in [2, 4, 6] {
            let rates = (0..<9).map { Float(max(0.2, 1 - 0.25 * Double(abs($0 - at)))) }
            let map = try rig.scene.rateMap(layers: [(rates, rates), (rates, rates)])
            let size = Size(map.physicalSize(layer: 0))
            let packing = try #require(FoveatedUpscale.packing(map: map, layer: 0, physicalSize: size, detail: 0.5))
            let screen = map.screenCoordinates(
                physicalCoordinates: MTLCoordinate2D(x: Float(packing.x.centre), y: Float(packing.y.centre)), layer: 0)
            let expected = Float(rig.scene.screenSize) * Float(at) / 8
            #expect(abs(screen.x - expected) < 0.1 * Float(rig.scene.screenSize))
            #expect(abs(screen.y - expected) < 0.1 * Float(rig.scene.screenSize))
            #expect(FoveatedUpscale.packing(map: map, layer: 0, physicalSize: size, detail: 1) == nil)
        }
    }

    /// Mean squared error in display terms over one part of an eye.
    private static func psnr(_ a: StereoSceneImage, _ b: StereoSceneImage, where keep: (Int, Int) -> Bool) -> Double {
        var sum = 0.0, count = 0.0
        for y in 0..<a.height {
            for x in 0..<a.width where keep(x, y) {
                let d = a[x, y] - b[x, y]
                sum += Double(d.x * d.x + d.y * d.y + d.z * d.z) / 3
                count += 1
            }
        }
        return count > 0 && sum > 0 ? 10 * log10(count / sum) : 99
    }

    @Test("The packed frame matches the direct one: centre as sharp as without packing, periphery in place, fewer rays",
          arguments: [Float(0.67), 0.5])
    func rendersInPlace(scale: Float) async throws {
        guard let rig = try await FoveatedUpscaleTests.rig(.bgra8Unorm_srgb) else { return }
        let map = try rig.map(quality: 1)
        let eyes = rig.eyes()
        let clear = rig.clear(passthrough: false)
        let reference = try rig.drawable()
        try await rig.renderReference(map: map, eyes: eyes, into: reference, clearColor: clear)
        var plainCentre: [Double] = []
        var plainRays = 0
        for detail in QualityConfig.visionPeripheralDetailOptions {
            var inputs = try rig.inputs(map: map, scale: scale)
            for eye in inputs.eyes.indices {
                inputs.eyes[eye].packing = FoveatedUpscale.packing(map: map, layer: eye,
                                                                   physicalSize: inputs.eyes[eye].physicalSize,
                                                                   detail: detail)
            }
            let (plan, entry) = try rig.plan(inputs)
            #expect(plan.path == .spatial)
            let drawable = try rig.drawable()
            try await rig.renderUpscaled(plan: plan, entry: entry, inputs: inputs, eyes: eyes, sceneClear: clear,
                                         landings: [.init(plan: plan, drawable: drawable, clearColor: clear)])
            let expected = try await rig.read(reference, inputs: inputs)
            let actual = try await rig.read(drawable, inputs: inputs)
            let rays = plan.eyes.reduce(0) { $0 + $1.contentSize.pixels }
            var centres: [Double] = [], edges: [Double] = []
            for eye in 0..<2 {
                let size = inputs.eyes[eye].physicalSize
                let packing = try #require(FoveatedUpscale.packing(map: map, layer: eye, physicalSize: size, detail: 0.5))
                func central(_ x: Int, _ y: Int) -> Bool {
                    abs(Double(x) - packing.x.centre) < packing.x.clear && abs(Double(y) - packing.y.centre) < packing.y.clear
                }
                centres.append(Self.psnr(expected[eye].color, actual[eye].color, where: central))
                edges.append(Self.psnr(expected[eye].color, actual[eye].color) { !central($0, $1) })
                // In place: the periphery matches best where it was landed, not
                // three physical pixels to any side.
                let landed = Self.psnr(expected[eye].color, actual[eye].color) { x, y in
                    !central(x, y) && x >= 3 && y >= 3 && x < size.width - 3 && y < size.height - 3
                }
                for shift in [(3, 0), (-3, 0), (0, 3), (0, -3)] {
                    var moved = actual[eye].color
                    for y in 3..<(size.height - 3) {
                        for x in 3..<(size.width - 3) {
                            moved.pixels[y * size.width + x] = actual[eye].color[x + shift.0, y + shift.1]
                        }
                    }
                    let other = Self.psnr(expected[eye].color, moved) { x, y in
                        !central(x, y) && x >= 3 && y >= 3 && x < size.width - 3 && y < size.height - 3
                    }
                    #expect(landed > other, "shift \(shift): \(landed) dB in place, \(other) dB moved")
                }
            }
            if detail == 1 {
                plainCentre = centres
                plainRays = rays
            } else {
                #expect(Double(rays) < 0.75 * Double(plainRays))
                for eye in 0..<2 { #expect(centres[eye] > plainCentre[eye] - 0.7) }
                for eye in 0..<2 { #expect(edges[eye] > 15) }
            }
        }
    }
}
#endif
