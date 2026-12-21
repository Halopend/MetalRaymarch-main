import Foundation
import Testing
@testable import Threshold

/// The guard that keeps rings from dropping out runs by itself on reversed box
/// limits. Scenes can only opt out, so a file that never heard of it is safe.
@Suite("Kleinian Hole Guard")
struct KleinianHoleGuardTests {
    static let skipSlot = 13

    @Test("Skip Hole Guard is a Kleinian toggle in slot 13, off by default")
    func catalogEntryKeepsTheGuardByDefault() throws {
        let descriptor = try #require(FormulaCatalog.shared.descriptor(for: .kleinian))
        let skip = try #require(descriptor.params.first { $0.index == Self.skipSlot })
        #expect(skip.name == "Skip Hole Guard")
        #expect(skip.isBool == true && skip.default == 0)
        #expect(!descriptor.params.contains { $0.index == 14 })
        let params = FormulaCatalog.shared.buildParams(for: .kleinian)
        #expect(FormulaCatalog.getParam(params, index: Self.skipSlot) == 0)
    }

    @Test("The shader turns the guard on from the limits, not from a scene flag")
    func shaderGuardIsAutomatic() throws {
        let header = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Threshold/Formulas/Kleinian/Kleinian.h")
        let source = try String(contentsOf: header, encoding: .utf8)
        let rule = "guardFolds = fp.params[13] < 0.5f && any(mins > maxs) && sphFold > 0.0f;"
        // Once in the coloring version, once in the distance-only one.
        #expect(source.components(separatedBy: rule).count - 1 == 2)
        #expect(!source.contains("fp.params[14]"))
    }
}
