import Foundation
import Testing
@testable import Threshold

@Suite("Gradient state persistence")
struct GradientStateCodableTests {
    @Test("Every preset round-trips through JSON unchanged")
    func presetsRoundTrip() throws {
        for preset in GradientPreset.allCases {
            let state = GradientState(preset: preset)
            let data = try JSONEncoder().encode(state)
            #expect(try JSONDecoder().decode(GradientState.self, from: data) == state, "\(preset)")
        }
    }

    @Test("A custom gradient (no preset) round-trips and keeps preset nil")
    func customRoundTrip() throws {
        var state = GradientState()
        state.gradientPreset = nil
        let decoded = try JSONDecoder().decode(GradientState.self, from: JSONEncoder().encode(state))
        #expect(decoded == state)
        #expect(decoded.gradientPreset == nil)
    }

    @Test("Archives with the retired useGradientColoring field still decode")
    func legacyFieldIsIgnored() throws {
        let state = GradientState(preset: .classic)
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
        object["useGradientColoring"] = true
        let legacy = try JSONSerialization.data(withJSONObject: object)
        #expect(try JSONDecoder().decode(GradientState.self, from: legacy) == state)
    }
}
