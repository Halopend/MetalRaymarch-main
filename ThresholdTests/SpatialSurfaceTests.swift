import Testing
import simd
@testable import Threshold

@Suite("Spatial preview surface nets")
struct SpatialSurfaceTests {
    private let side = 25

    private func samples(_ distance: (SIMD3<Float>) -> Float) -> [Float] {
        let mid = side/2
        var result: [Float] = []
        for z in -mid...mid {
            for y in -mid...mid {
                for x in -mid...mid {
                    result.append(distance([Float(x), Float(y), Float(z)]))
                }
            }
        }
        return result
    }

    @Test("Both cavity walls survive, with outward winding and a hollow cut face")
    func shell() throws {
        let field = samples { abs(simd_length($0) - 7) - 1.6 }
        let mesh = try SpatialSurface(samples: field, side: side, level: 0)
        var inner = 0, outer = 0, cap = 0
        for face in mesh.faces {
            let i = face.indices
            let a = mesh.vertices[Int(i.x)], b = mesh.vertices[Int(i.y)]
            let c = mesh.vertices[Int(i.z)], d = mesh.vertices[Int(i.w)]
            let centre = (a + b + c + d) / 4
            let normal = simd_cross(c - a, d - b)
            if face.part == .section {
                if a.z == 0 && b.z == 0 && c.z == 0 && d.z == 0 {
                    cap += 1
                    #expect(normal.z > 0)
                    #expect(simd_length(centre) > 5)
                }
            } else if simd_length(centre) < 7 {
                inner += 1
                #expect(simd_dot(normal, centre) < 0)
            } else {
                outer += 1
                #expect(simd_dot(normal, centre) > 0)
            }
        }
        #expect(inner > 0 && outer > 0 && cap > 0)
        #expect(abs(mesh.radius - 8.6) < 0.2)
    }

    @Test("Both mesh variants are closed and coarsening preserves both halves")
    func budget() throws {
        let field = samples { simd_length($0) - 8.5 }
        let mesh = try SpatialSurface(samples: field, side: side, level: 0, faceBudget: 600)
        #expect(!mesh.faces.isEmpty && mesh.faces.count <= 600)
        for excluded in [SpatialSurface.Part.front, .section] {
            var uses: [SIMD2<Int32>: Int] = [:]
            for face in mesh.faces where face.part != excluded {
                for i in 0..<4 {
                    let a = face.indices[i], b = face.indices[(i+1)%4]
                    uses[SIMD2(min(a,b), max(a,b)), default: 0] += 1
                }
            }
            #expect(!uses.isEmpty && uses.values.allSatisfy { $0 == 2 })
        }
    }

    @Test("Empty or invalid samples cannot create a surface")
    func invalid() throws {
        for f: Float in [1, .nan, .infinity] {
            let mesh = try SpatialSurface(samples: samples { _ in f }, side: side, level: 0)
            #expect(mesh.faces.isEmpty)
        }
    }
}
