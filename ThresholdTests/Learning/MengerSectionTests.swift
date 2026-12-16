import Testing
import simd
@testable import Threshold

struct MengerSectionTests {
    @Test("The center layer retains four corners at each level", arguments: 1...3)
    func construction(_ level: Int) {
        let section = MengerSection(level: level, plane: .horizontal, offset: 0)
        #expect(section.cubeCount == [20, 400, 8000][level - 1])
        let cuts = section.faces.filter(\.isCut)
        #expect(cuts.count == [4, 16, 64][level - 1])
        #expect(cuts.allSatisfy { $0.vertices.count == 4 })
    }

    @Test("The oblique plane cuts genuine solid cells and leaves the central tunnel open")
    func centralStar() {
        let section = MengerSection(level: 1, plane: .diagonal, offset: 0)
        let cuts = section.faces.filter(\.isCut)
        #expect(cuts.filter { $0.vertices.count == 6 }.count == 6)
        #expect(cuts.filter { $0.vertices.count == 3 }.count == 6)
        #expect(cuts.allSatisfy { face in
            // At least two coordinates remain outside the middle third.
            let mid = face.vertices.reduce(.zero, +) / Float(face.vertices.count)
            return (0..<3).filter { abs(mid[$0]) >= 1 / (3 * sqrt(Float(3))) }.count >= 2
        })
    }

    @Test("Opposite cuts reconstruct the volume of the original sponge", arguments: [0, 35, 90])
    func volume(_ offset: Int) {
        for plane in [MengerSection.Plane.horizontal, .diagonal] {
            var volume = 0.0
            for position in [-offset, offset] {
                let section = MengerSection(level: 2, plane: plane, offset: position)
                let clipped = section.faces.allSatisfy { face in
                    face.vertices.allSatisfy { vertex in
                        let h = simd_dot(vertex, plane.normal) - section.distance
                        return face.isCut ? abs(h) < 1e-5 : h < 1e-5
                    }
                }
                #expect(clipped)
                // Signed volume of tetrahedra spanning the origin and each
                // outward-wound triangle detects open cuts or reversed faces.
                for face in section.faces {
                    let p = face.vertices
                    for i in 2..<p.count {
                        volume += Double(simd_dot(p[0], simd_cross(p[i - 1], p[i]))) / 6
                    }
                }
            }
            let expected = 8 / (3 * sqrt(3.0)) * (400.0 / 729)
            #expect(abs(volume - expected) < 1e-5)
        }
    }
}
