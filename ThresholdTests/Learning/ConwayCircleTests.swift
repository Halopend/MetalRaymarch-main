import Testing
import simd
@testable import Threshold

struct ConwayCircleTests {
    @Test func extensions() throws {
        for points in [ConwayCircle.initial, ConwayCircle.regular] {
            let circle = try #require(ConwayCircle(points))
            for i in 0..<3 {
                for end in circle.endpoints(at: i) {
                    #expect(abs(simd_distance(points[i], end) - circle.lengths[i]) < 1e-9)
                    #expect(abs(simd_distance(circle.center, end) - circle.radius) < 1e-9)
                }
            }
        }
        #expect(ConwayCircle([.zero, .zero, .zero]) == nil)
        #expect(SymmetryTopic.symmetry.next == .conway)
    }
}
