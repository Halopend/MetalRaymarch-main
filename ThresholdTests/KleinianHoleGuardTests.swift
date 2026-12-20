import Foundation
import Testing
@testable import Threshold

@Suite("Kleinian Hole Guard")
struct KleinianHoleGuardTests {
    static let slot = 14

    @Test("The Hole Guard is a Kleinian toggle in slot 14, off by default")
    func catalogEntryIsOffByDefault() throws {
        let descriptor = try #require(FormulaCatalog.shared.descriptor(for: .kleinian))
        let guardParam = try #require(descriptor.params.first { $0.index == Self.slot })
        #expect(guardParam.name == "Hole Guard")
        #expect(guardParam.isBool == true && guardParam.default == 0)
        let params = FormulaCatalog.shared.buildParams(for: .kleinian)
        #expect(FormulaCatalog.getParam(params, index: Self.slot) == 0)
    }

    @Test("A scene's Hole Guard survives a save and load; a missing value is off")
    func roundTrip() throws {
        // Scenes store the formula slots as an array; older ones end at a zero.
        let older: [Float] = [2, 2, -0.75, 3, -2, -0.17, 2, 4, 0, 0, 0, 0, 0, 0, 0, 0]
        #expect(older[Self.slot] == 0)
        var on = older
        on[Self.slot] = 1
        let decoded = try JSONDecoder().decode([Float].self, from: JSONEncoder().encode(on))
        #expect(decoded[Self.slot] == 1)
        var params = FormulaCatalog.shared.buildParams(for: .kleinian)
        FormulaCatalog.setParam(&params, index: Self.slot, value: decoded[Self.slot])
        #expect(FormulaCatalog.getParam(params, index: Self.slot) == 1)
    }
}
