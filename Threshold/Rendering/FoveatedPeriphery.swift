//
//  FoveatedPeriphery.swift
//  Threshold
//
//  An extra falloff on top of the compositor's foveation map (Peripheral
//  Detail on Vision Pro).
//
//  The compositor hands out a rasterization rate map that already spends fewer
//  pixels away from the fovea. The foveated upscale then thins those PHYSICAL
//  pixels evenly, so the edge of vision keeps the same share of rays as its
//  centre. This squeezes the periphery further before the thinning: along each
//  axis the physical coordinate p is mapped to a PACKED coordinate v, and the
//  low-resolution scene, the scalers and the march guide all work in packed
//  space. Only the two ends know about it: the physical → screen tables are
//  composed with v → p, and the landing pass reads physical pixel p at v(p).
//
//  With d the distance from the fovea's centre and P the physical extent:
//      W(d) = d                                    d ≤ clear = 0.2 P
//      W(d) = clear + R ln(1 + (d − clear) / R)    d ≤ half = 0.5 P
//      W(d) = W(half) + m (d − half)               beyond
//  W' is 1, then R / (R + d − clear), then m. Choosing
//  R = (half − clear) · m / (1 − m) makes W'(half) = m, so W has a continuous
//  slope that never rises and never drops below m: m is the ray density left
//  at the edge, and 1 / m the most any fragment spacing can grow.
//
//  v(p) = origin ± W(|p − centre|) with centre and origin whole numbers, so
//  inside the clear zone packed and physical pixels coincide exactly and the
//  landing reads the reconstruction texel for texel, as it does without this.
//
//  W is concave, so W(c) + W(P − c) is largest at c = P / 2. That bounds the
//  packed size wherever the fovea goes, and the texture pool is sized from the
//  bound: a moving fovea never asks for a rebuild.
//

import Foundation
import Metal
import simd

extension FoveatedUpscale {
    /// One axis of the packing.
    struct AxisPacking: Equatable, Sendable {
        static let clearFraction = 0.2
        static let halfFraction = 0.5

        /// Physical extent, and the ray density left at the edge (0 < m < 1).
        let extent: Int
        let edgeDensity: Double
        let centre: Double
        let origin: Double
        let clear: Double
        let half: Double
        let falloff: Double
        /// v(P): the packed extent, not rounded.
        let packedExtent: Double

        init(extent: Int, centre: Double, edgeDensity: Double) {
            let physical = Double(max(1, extent))
            self.extent = max(1, extent)
            self.edgeDensity = edgeDensity
            clear = physical * Self.clearFraction
            half = physical * Self.halfFraction
            falloff = (half - clear) * edgeDensity / (1 - edgeDensity)
            self.centre = min(max((centre.isFinite ? centre : physical / 2).rounded(), 0), physical)
            func packed(_ d: Double, _ clear: Double, _ half: Double, _ falloff: Double) -> Double {
                Self.packedDistance(d, clear: clear, half: half, falloff: falloff, edgeDensity: edgeDensity)
            }
            origin = packed(self.centre, clear, half, falloff).rounded(.up)
            packedExtent = origin + packed(physical - self.centre, clear, half, falloff)
        }

        /// W(d).
        static func packedDistance(_ d: Double, clear: Double, half: Double, falloff: Double,
                                   edgeDensity: Double) -> Double {
            if d <= clear { return d }
            return clear + falloff * log(1 + (min(d, half) - clear) / falloff) + edgeDensity * max(0, d - half)
        }

        /// v(p).
        func packed(_ p: Double) -> Double {
            let d = p - centre
            let w = Self.packedDistance(abs(d), clear: clear, half: half, falloff: falloff, edgeDensity: edgeDensity)
            return origin + (d < 0 ? -w : w)
        }

        /// p(v), held inside the physical extent.
        func physical(_ v: Double) -> Double {
            let w = abs(v - origin)
            let packedHalf = Self.packedDistance(half, clear: clear, half: half, falloff: falloff,
                                                 edgeDensity: edgeDensity)
            let d: Double
            if w <= clear {
                d = w
            } else if w <= packedHalf {
                d = clear + falloff * (exp((w - clear) / falloff) - 1)
            } else {
                d = half + (w - packedHalf) / edgeDensity
            }
            return min(max(centre + (v < origin ? -d : d), 0), Double(extent))
        }

        /// Whole packed pixels that hold the axis wherever the fovea is.
        static func largestPackedExtent(extent: Int, edgeDensity: Double) -> Int {
            let axis = AxisPacking(extent: extent, centre: Double(extent) / 2, edgeDensity: edgeDensity)
            // One more than the centred extent: `origin` rounds up, and the
            // bound W(c) + W(P − c) + 1 holds for every centre.
            return min(axis.extent, Int(axis.packedExtent.rounded(.up)) + 1)
        }
    }

    struct Packing: Equatable, Sendable {
        var x: AxisPacking
        var y: AxisPacking

        var size: Size {
            Size(width: Int(x.packedExtent.rounded(.up)), height: Int(y.packedExtent.rounded(.up)))
        }
        var largestSize: Size {
            Size(width: AxisPacking.largestPackedExtent(extent: x.extent, edgeDensity: x.edgeDensity),
                 height: AxisPacking.largestPackedExtent(extent: y.extent, edgeDensity: y.edgeDensity))
        }
    }

    /// Whether a Peripheral Detail value asks for any packing.
    static func packs(_ detail: Float) -> Bool {
        detail.isFinite && detail > 0 && detail < 0.995
    }

    /// The packing for one eye's map layer, centred where the map is densest.
    /// Nil when the detail is full or the layer is unusable.
    static func packing(map: MTLRasterizationRateMap, layer: Int, physicalSize: Size, detail: Float) -> Packing? {
        guard packs(detail), layer >= 0, layer < map.layerCount,
              physicalSize.width >= 64, physicalSize.height >= 64 else { return nil }
        let density = Double(max(detail, 0.2))
        let middle = SIMD2<Float>(Float(physicalSize.width), Float(physicalSize.height)) * 0.5
        let granularity = map.physicalGranularity
        let x = densestPosition(extent: physicalSize.width, step: granularity.width) {
            map.screenCoordinates(physicalCoordinates: MTLCoordinate2D(x: $0, y: middle.y), layer: layer).x
        }
        let y = densestPosition(extent: physicalSize.height, step: granularity.height) {
            map.screenCoordinates(physicalCoordinates: MTLCoordinate2D(x: middle.x, y: $0), layer: layer).y
        }
        return Packing(x: AxisPacking(extent: physicalSize.width, centre: x, edgeDensity: density),
                       y: AxisPacking(extent: physicalSize.height, centre: y, edgeDensity: density))
    }

    /// Middle of the stretch where a physical pixel covers the least screen:
    /// the map's fovea along one axis. The rate can only change at multiples
    /// of the map's granularity, so sampling there sees every rate.
    static func densestPosition(extent: Int, step: Int, screen: (Float) -> Float) -> Double {
        let step = max(1, step)
        var spans: [(from: Double, to: Double, slope: Double)] = []
        var from = 0
        var fromScreen = Double(screen(0))
        while from < extent {
            let to = min(extent, from + step)
            let toScreen = Double(screen(Float(to)))
            let slope = (toScreen - fromScreen) / Double(to - from)
            if slope.isFinite, slope > 0 { spans.append((Double(from), Double(to), slope)) }
            from = to
            fromScreen = toScreen
        }
        guard let least = spans.map(\.slope).min() else { return Double(extent) / 2 }
        let dense = spans.filter { $0.slope <= least * 1.05 }
        let weight = dense.reduce(0) { $0 + $1.to - $1.from }
        return dense.reduce(0) { $0 + ($1.from + $1.to) * 0.5 * ($1.to - $1.from) } / weight
    }

    /// Knot spacing of the packed tables. v → p curves between the map's own
    /// knots; at 2 the straight segments are within 0.02 physical pixels.
    static let packedLUTStep = 2

    static func lutLayout(packing: Packing, baseOffset: Int) -> LUTLayout {
        let countX = lutKnotCount(physical: packing.size.width, step: packedLUTStep)
        let countY = lutKnotCount(physical: packing.size.height, step: packedLUTStep)
        return LUTLayout(offset: SIMD2(UInt32(baseOffset), UInt32(baseOffset + countX)),
                         count: SIMD2(UInt32(countX), UInt32(countY)),
                         step: SIMD2(repeating: Float(packedLUTStep)))
    }

    /// Writes one eye's packed tables: knot i holds the screen coordinate of
    /// packed coordinate i · step. The map's own tables are built first and
    /// read at p(v), which costs far fewer map queries than asking per knot.
    static func fillLUT(map: MTLRasterizationRateMap, layer: Int, physicalSize: Size, packing: Packing,
                        layout: LUTLayout, into floats: UnsafeMutableBufferPointer<Float>) {
        guard let base = makeLUT(map: map, layer: layer, physicalSize: physicalSize),
              floats.count >= Int(layout.offset.x) + layout.floatCount else { return }
        base.floats.withUnsafeBufferPointer { source in
            func fill(_ axis: AxisPacking, offset: UInt32, count: UInt32, step: Float, sourceOffset: UInt32,
                      sourceCount: UInt32, sourceStep: Float) {
                func screen(_ v: Double) -> Float {
                    lutLerp(source, offset: sourceOffset, count: sourceCount, step: sourceStep,
                            position: Float(axis.physical(v)))
                }
                for index in 0..<Int(count) {
                    let v = Double(index) * Double(step)
                    if v <= axis.packedExtent || index == 0 {
                        floats[Int(offset) + index] = screen(v)
                    } else {
                        // Past the end: continue the last segment, so that the
                        // shader's lerp gives the far edge exactly at v(P).
                        let start = Double(index - 1) * Double(step)
                        let from = Double(floats[Int(offset) + index - 1])
                        let run = max(axis.packedExtent - start, 1e-3)
                        let slope = (Double(screen(axis.packedExtent)) - from) / run
                        floats[Int(offset) + index] = Float(from + slope * Double(step))
                    }
                }
            }
            fill(packing.x, offset: layout.offset.x, count: layout.count.x, step: layout.step.x,
                 sourceOffset: base.layout.offset.x, sourceCount: base.layout.count.x, sourceStep: base.layout.step.x)
            fill(packing.y, offset: layout.offset.y, count: layout.count.y, step: layout.step.y,
                 sourceOffset: base.layout.offset.y, sourceCount: base.layout.count.y, sourceStep: base.layout.step.y)
        }
    }
}
