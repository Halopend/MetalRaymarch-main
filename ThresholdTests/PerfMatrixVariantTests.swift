import Foundation
import Testing
@testable import Threshold

@Suite("Device A/B matrix variants")
struct PerfMatrixVariantTests {
    @Test("Axes form a cross product in the order given, with combined labels")
    func crossProduct() throws {
        let variants = try #require(PerfMatrixVariant.parse("q=0.33,0.7;fp=off,sharp"))
        #expect(variants.map(\.label) == [
            "q=0.33 fp=off", "q=0.33 fp=sharp", "q=0.7 fp=off", "q=0.7 fp=sharp",
        ])
        var quality = QualityConfig()
        variants[3].apply(&quality)
        #expect(quality.renderQuality == 0.7)
        #expect(quality.foveatedFootprint)
        #expect(quality.foveatedSharpFovea)
        variants[0].apply(&quality)
        #expect(quality.renderQuality == 0.33)
        #expect(!quality.foveatedFootprint)
        #expect(!quality.foveatedSharpFovea)
    }

    @Test("Footprint values map onto the two QualityConfig switches")
    func footprintValues() throws {
        let variants = try #require(PerfMatrixVariant.parse("fp=coarsen"))
        var quality = QualityConfig()
        quality.foveatedFootprint = false
        quality.foveatedSharpFovea = true
        variants[0].apply(&quality)
        #expect(quality.foveatedFootprint)
        #expect(!quality.foveatedSharpFovea)
    }

    @Test("Render quality is clamped to the compositor's range and waits longer to settle")
    func qualityClampAndSettle() throws {
        let variants = try #require(PerfMatrixVariant.parse("q=5"))
        var quality = QualityConfig()
        variants[0].apply(&quality)
        #expect(quality.renderQuality == QualityConfig.visionMaxRenderQuality)
        #expect(variants[0].settleSeconds > PerfMatrixVariant(label: "x", apply: { _ in }).settleSeconds)
    }

    @Test("Malformed specs are rejected and the environment falls back to the default matrix")
    func malformed() {
        #expect(PerfMatrixVariant.parse("q=abc") == nil)
        #expect(PerfMatrixVariant.parse("zz=1") == nil)
        #expect(PerfMatrixVariant.parse("q") == nil)
        #expect(PerfMatrixVariant.parse("fp=") == nil)
        let fallback = PerfMatrixVariant.fromEnvironment(["THRESHOLD_PERF_MATRIX": "nonsense"])
        #expect(fallback.count == PerfMatrixVariant.defaultMatrix.count)
        #expect(PerfMatrixVariant.defaultMatrix.count == 9)
    }
}
