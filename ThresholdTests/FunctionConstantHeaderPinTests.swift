//
//  FunctionConstantHeaderPinTests.swift
//  ThresholdTests
//
//  Cross-language lockstep pin for the function-constant map (TECH_DEBT #21
//  residual). The numeric source of truth is the C enum in
//  `Threshold/Rendering/ShaderTypes.h`, which every app / Quick Look /
//  benchmark target consumes through its bridging header; the Swift side reads
//  the same enum plus the alias extension in `Rendering/Core/FunctionConstantIndices.swift`.
//  Nothing else cross-checked the two representations against each other.
//
//  This test parses the header at test time and asserts every index the Swift
//  side uses agrees with the header declaration, so a renumbered or renamed
//  member fails here instead of silently baking the wrong feature toggles into
//  a specialized pipeline — the exact failure mode realized in
//  MacBenchmarkHarness when 17/18 were swapped (register #21, fixed 2026-10).
//

import Foundation
import Testing
@testable import Threshold

@Suite("Function-constant header lockstep")
struct FunctionConstantHeaderPinTests {

    /// Swift alias (`FunctionConstantIndices.swift`) paired with the C
    /// enumerator it aliases, for every function constant the Swift side
    /// consumes. Adding a member to `ShaderTypes.h` means adding a row here —
    /// the count assertions fail until you do, which is the point.
    static let expectedIndices: [(alias: FunctionConstantIndex, cName: String)] = [
        (.fractalIterations, "FCIndexFractalIterations"),
        (.shadowIterations, "FCIndexShadowIterations"),
        (.safetyBubbleEnabled, "FCIndexSafetyBubbleEnabled"),
        (.hasSpaceWarp, "FCIndexHasSpaceWarp"),
        (.qualityMode, "FCIndexQualityMode"),
        (.fractalType, "FCIndexFractalType"),
        (.neonModeEnabled, "FCIndexNeonModeEnabled"),
        (.shadowsEnabled, "FCIndexShadowsEnabled"),
        (.mandelbulbPower, "FCIndexMandelbulbPower"),
        (.sphereProjectionEnabled, "FCIndexSphereProjection"),
        (.hasHandField, "FCIndexHasHandField"),
        (.warpTypeMask, "FCIndexWarpTypeMask"),
        (.hasScenePrimitives, "FCIndexHasScenePrimitives"),
        (.bubbleSphere, "FCIndexBubbleSphere"),
        (.smartAdvance, "FCIndexSmartAdvance"),
        (.coneCoverageAA, "FCIndexConeCoverageAA"),
        (.marchGuide, "FCIndexMarchGuide"),
    ]

    /// Header members that stay declared (so user formula source naming the
    /// matching `FC_*` constant still compiles) but that no pipeline bakes, so
    /// the Swift side deliberately has no alias. Pinned to their slot.
    static let retiredDeclared: [(cName: String, index: Int)] = [
        ("FCIndexColorIterations", 9),
    ]

    @Test("FunctionConstantIndex aliases agree with the ShaderTypes.h C enum")
    func aliasesMatchHeaderEnum() throws {
        let map = try Self.parseHeaderEnum()

        // Exactly one declaration per expected member — no duplicates in the
        // header and no missing member.
        for (alias, cName) in Self.expectedIndices {
            guard let declared = map[cName] else {
                Issue.record("Header declares no value for \(cName); either it was renamed or removed — update FunctionConstantIndices.swift, this table, and every setConstantValue call site together.")
                return
            }
            #expect(declared == alias.rawValue,
                    "\(cName) declares \(declared) in ShaderTypes.h but the Swift side resolves to \(alias.rawValue) — cross-language drift (register #21 class).")
        }
        for (cName, index) in Self.retiredDeclared {
            #expect(map[cName] == index,
                    "Retired \(cName) must keep slot \(index) in ShaderTypes.h (ShaderConfig.h still declares it).")
        }
        let pinned = Self.expectedIndices.count + Self.retiredDeclared.count
        #expect(map.count == pinned,
                "ShaderTypes.h declares \(map.count) FCIndex* members but the Swift alias table plus the retired list pin \(pinned); extend both sides together.")
    }

    @Test("Every declared index is unique; the DE-tail pair is pinned")
    func indicesAreUniqueAndTailPinned() throws {
        let map = try Self.parseHeaderEnum()
        let declared = map.values.sorted()
        #expect(Set(declared).count == declared.count,
                "Duplicate function-constant index in ShaderTypes.h.")

        // The exact swap that shipped in MacBenchmarkHarness (#21): 17 is sphere
        // projection, 18 is the tracked-hand DE tail. Pinned so the label/value
        // pairing cannot regress.
        #expect(map["FCIndexSphereProjection"] == 17)
        #expect(map["FCIndexHasHandField"] == 18)
    }

    // MARK: - Header parsing

    static func parseHeaderEnum() throws -> [String: Int] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()              // ThresholdTests/
            .deletingLastPathComponent()              // repo root
            .appendingPathComponent("Threshold/Rendering/ShaderTypes.h")
        let source = try String(contentsOf: url, encoding: .utf8)

        // Matches members like `FCIndexSphereProjection    = 17, // ...` and
        // ignores comment mentions without `= <number>` after the name.
        let pattern = try NSRegularExpression(pattern: "\\b(FCIndex[A-Za-z0-9]+)\\s*=\\s*(\\d+)")
        let range = NSRange(source.startIndex..<source.endIndex, in: source)
        var map: [String: Int] = [:]
        for match in pattern.matches(in: source, range: range) {
            guard let nameRange = Range(match.range(at: 1), in: source),
                  let valueRange = Range(match.range(at: 2), in: source) else { continue }
            let name = String(source[nameRange])
            map[name] = Int(source[valueRange])
        }
        guard !map.isEmpty else {
            Issue.record("Parsed no FCIndex* members from \(url.path) — the parse pattern or header format changed; fix the parser, do not delete the pins.")
            return [:]
        }
        return map
    }
}