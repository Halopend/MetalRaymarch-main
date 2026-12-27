import Foundation
import Testing
@testable import Threshold

@Suite("Parameter slider tools")
struct ParameterSliderToolsTests {
    @MainActor
    private func makeTools() -> (ParameterSliderTools, UserDefaults, String) {
        let suite = "ParameterSliderToolsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        return (ParameterSliderTools(defaults: defaults), defaults, suite)
    }

    @Test("Stored slider ranges respect hard limits and one-sided shader floors")
    @MainActor
    func shaderLimits() {
        let (tools, defaults, suite) = makeTools()
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = ControlCatalog.edgeAntiAliasing.id
        #expect(!tools.setBound(.upper, to: 2, for: key, default: 0...1))
        #expect(tools.setBound(.lower, to: -2, for: "twist", default: 0...2))
        #expect(tools.setBound(.upper, to: 8, for: "twist", default: 0...2))
        #expect(tools.effectiveRange(for: "twist", default: 0...2, minimum: 0) == 0...8)
        #expect(tools.effectiveRange(for: "twist", default: 0...2) == -2...8)
    }

    #if os(macOS)
    @Test("Four safety-limited controls accept a raised maximum, up to a ceiling",
          arguments: [(ControlCatalog.iterations, 40.0, 64.0), (ControlCatalog.colorIterations, 32, 64),
                      (ControlCatalog.maxRaySteps, 400, 800), (ControlCatalog.boundingShapeRadius, 25.5, 100)])
    @MainActor
    func raisedMaximum(spec: ControlSpec, raised: Double, ceiling: Double) {
        let (tools, defaults, suite) = makeTools()
        defer { defaults.removePersistentDomain(forName: suite) }
        let base = Double(spec.range.lowerBound)...Double(spec.range.upperBound)

        #expect(!tools.setBound(.lower, to: base.lowerBound - 1, for: spec.id, default: base))
        #expect(tools.setBound(.upper, to: raised, for: spec.id, default: base))
        #expect(tools.effectiveRange(for: spec.id, default: base) == base.lowerBound...raised)
        #expect(tools.setBound(.upper, to: 1_000_000, for: spec.id, default: base))
        #expect(tools.effectiveRange(for: spec.id, default: base) == base.lowerBound...ceiling)
        #expect(tools.setBound(.upper, to: base.lowerBound, for: spec.id, default: base))
        #expect(!tools.isOverridden(spec.id), "never lowered below the built-in maximum")
    }
    #endif

    @Test("Overriding one bound keeps the other built-in")
    @MainActor
    func overrideOneBound() {
        let (tools, defaults, suite) = makeTools()
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(tools.effectiveRange(for: "k", default: 0...3) == 0...3)
        #expect(tools.setBound(.upper, to: 12, for: "k", default: 0...3))
        #expect(tools.effectiveRange(for: "k", default: 0...3) == 0...12)
        #expect(tools.overrides["k"] == ParameterRangeOverride(lower: nil, upper: 12))
        #expect(tools.effectiveRange(for: "other", default: 0...3) == 0...3)
    }

    @Test("Inverted or non-finite bounds are rejected")
    @MainActor
    func rejectsInvalidBounds() {
        let (tools, defaults, suite) = makeTools()
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(!tools.setBound(.lower, to: 5, for: "k", default: 0...3))
        #expect(!tools.setBound(.upper, to: 0, for: "k", default: 0...3))
        #expect(!tools.setBound(.upper, to: .infinity, for: "k", default: 0...3))
        #expect(!tools.hasOverrides)
    }

    @Test("Setting a bound back to the built-in value clears the override")
    @MainActor
    func builtInValueClears() {
        let (tools, defaults, suite) = makeTools()
        defer { defaults.removePersistentDomain(forName: suite) }

        tools.setBound(.lower, to: -2, for: "k", default: 0...3)
        #expect(tools.isOverridden("k"))
        tools.setBound(.lower, to: 0, for: "k", default: 0...3)
        #expect(!tools.isOverridden("k"))
        tools.setBound(.upper, to: 9, for: "k", default: 0...3)
        tools.setBound(.upper, to: nil, for: "k", default: 0...3)
        #expect(!tools.hasOverrides)
    }

    @Test("Overrides persist and reset")
    @MainActor
    func persistence() {
        let (tools, defaults, suite) = makeTools()
        defer { defaults.removePersistentDomain(forName: suite) }

        tools.setBound(.upper, to: 8, for: "a", default: 0...1)
        tools.setBound(.lower, to: -1, for: "b", default: 0...1)
        let reloaded = ParameterSliderTools(defaults: defaults)
        #expect(reloaded.effectiveRange(for: "a", default: 0...1) == 0...8)
        #expect(reloaded.effectiveRange(for: "b", default: 0...1) == -1...1)

        reloaded.reset("a")
        #expect(ParameterSliderTools(defaults: defaults).overrides.keys.sorted() == ["b"])
        reloaded.resetAll()
        #expect(defaults.data(forKey: ParameterRangeOverrides.defaultsKey) == nil)
    }

    @Test("Value layers widen for an override but never narrow")
    func clampRangeOnlyWidens() {
        let base: ClosedRange<Float> = 0...3
        #expect(ParameterRangeOverrides.clampRange(base, widenedBy: .init(lower: nil, upper: 10)) == 0...10)
        #expect(ParameterRangeOverrides.clampRange(base, widenedBy: .init(lower: -4, upper: nil)) == -4...3)
        #expect(ParameterRangeOverrides.clampRange(base, widenedBy: .init(lower: 1, upper: 2)) == base)
        #expect(ParameterRangeOverrides.clampRange(base, widenedBy: .init(lower: 5, upper: 4)) == base)
    }

    @Test("A layer stack follows a widened range")
    func layerStackFollowsRange() {
        var stack = ParameterLayerStack(defaultValue: 1, range: 0...3, timestamp: 0)
        #expect(stack.apply(layer: .ui, value: 8, smoothingTime: 0, timestamp: 0) <= 3)
        stack.setRange(0...10)
        _ = stack.apply(layer: .ui, value: 8, smoothingTime: 0, timestamp: 1)
        #expect(stack.baseRawValue == 8)
    }

    @Test("Typed text parses through units and decimal commas")
    func parsing() {
        #expect(ParameterValueText.parse("35%") == 35)
        #expect(ParameterValueText.parse("1.5s") == 1.5)
        #expect(ParameterValueText.parse("-0,25") == -0.25)
        #expect(ParameterValueText.parse("\u{2212}3") == -3)
        #expect(ParameterValueText.parse(".5") == 0.5)
        #expect(ParameterValueText.parse("12 cm ahead") == 12)
        #expect(ParameterValueText.parse("Off") == nil)
        #expect(ParameterValueText.parse("") == nil)
    }

    @Test("Typed text follows the reader's region")
    func regionalParsing() {
        let frCA = Locale(identifier: "fr_CA"), de = Locale(identifier: "de_DE")
        let enUS = Locale(identifier: "en_US"), ar = Locale(identifier: "ar")
        #expect(ParameterValueText.parse("1\u{202F}234,5", locale: frCA) == 1234.5)
        #expect(ParameterValueText.parse("1\u{00A0}234,5", locale: frCA) == 1234.5)
        #expect(ParameterValueText.parse("1.234,5", locale: de) == 1234.5)
        #expect(ParameterValueText.parse("1,234.5", locale: enUS) == 1234.5)
        #expect(ParameterValueText.parse("-0,25", locale: enUS) == -0.25)
        #expect(ParameterValueText.parse("\u{0661}\u{0662}\u{066B}\u{0665}", locale: ar) == 12.5)
        #expect(ParameterValueText.parse("12 cm", locale: frCA) == 12)
        #expect(ParameterValueText.string(0.25, decimals: 2, locale: frCA) == "0,25")
        #expect(ParameterValueText.string(1234.5, decimals: 1, locale: enUS) == "1234.5")
        #expect(ParameterValueText.entryString(1.5, decimals: 1, locale: frCA) == "1,5")
        #expect(ParameterValueText.entryString(2, decimals: 2, locale: frCA) == "2")
        #expect(ParameterValueText.parse(ParameterValueText.entryString(0.125, decimals: 2, locale: frCA),
                                         locale: frCA) == 0.125)
    }

    @Test("Typed values convert, snap and clamp")
    func resolving() {
        #expect(ParameterValueText.resolve("50", entry: .percent, range: 0...1, step: nil) == 0.5)
        #expect(ParameterValueText.resolve("250", entry: .percent, range: 0...1, step: nil) == 1)
        #expect(ParameterValueText.resolve("-4", entry: .raw, range: 0...1, step: nil) == 0)
        #expect(ParameterValueText.resolve("1.3", entry: .raw, range: 0...10, step: 0.5) == 1.5)
        #expect(ParameterValueText.resolve("abc", entry: .raw, range: 0...1, step: nil) == nil)
    }

    @Test("Entry scale is inferred from how the value is displayed")
    func inference() {
        #expect(ParameterValueEntry.inferred(display: "35%", value: 0.35).fromEntry(50) == 0.5)
        #expect(ParameterValueEntry.inferred(display: "0%", value: 0).fromEntry(50) == 0.5)
        #expect(ParameterValueEntry.inferred(display: "35", value: 35).fromEntry(50) == 50)
        #expect(ParameterValueEntry.inferred(display: "0.35", value: 0.35).fromEntry(0.5) == 0.5)
        #expect(ParameterValueEntry.inferred(display: nil, value: 0.35).fromEntry(0.5) == 0.5)

        let centimetres = ParameterValueEntry.inferred(
            format: { $0 < 0.005 ? "At hand" : String(format: "%.0f cm ahead", $0 * 100) },
            range: 0...0.3
        )
        #expect(centimetres.fromEntry(15) == 0.15)
    }

    @Test("Entry fields are sized to the digits a slider accepts")
    func entryTemplates() {
        #expect(ParameterValueText.entryTemplate(for: 0...1, decimals: 2) == "0.0000")
        #expect(ParameterValueText.entryTemplate(for: -180...180, decimals: 1) == "-000.000")
        #expect(ParameterValueText.entryTemplate(for: 0...100, decimals: 0) == "000.00")
        #expect(ParameterValueText.entryTemplate(for: 0...8, decimals: 0) == "0.00")
        #expect(ParameterValueText.entryTemplate(for: 0...0.01, decimals: 4) == "0.000000")
        #expect(ParameterValueText.entryTemplate(for: 0...3, decimals: 2, extraIntegerDigits: 2) == "-000.0000")
    }

    @Test("Readout precision follows the range")
    func precision() {
        #expect(ParameterValueText.decimals(for: 0...1) == 2)
        #expect(ParameterValueText.decimals(for: 0...10) == 2)
        #expect(ParameterValueText.decimals(for: 0...0.01) == 4)
        #expect(ParameterValueText.decimals(for: 0...360) == 1)
        #expect(ParameterValueText.decimals(for: 0...5000) == 0)
        #expect(ParameterValueText.decimals(for: 0...8, step: 1) == 0)
        #expect(ParameterValueText.entryString(0.5, decimals: 2) == "0.5")
        #expect(ParameterValueText.entryString(35, decimals: 0) == "35")
        #expect(ParameterValueText.entryString(1.23456, decimals: 2) == "1.2346")
    }
}

@Suite("Formula clamp honours widened slider ranges", .serialized)
struct FormulaRangeOverrideClampTests {
    @Test("Continuous formula values survive beyond the default range with or without a saved override")
    @MainActor
    func widenedFormulaRange() {
        let settings = RenderSettings()
        settings.fractalType = .kleinian
        let id = ParameterTargetID.formula(fractalType: .kleinian, formulaIndex: 4, name: "Maxs.x")
        defer { ParameterRangeOverrides.publish([:]) }

        ParameterRangeOverrides.publish([:])
        settings.setManualFormulaParamOverride(index: 4, value: 4.5)
        #expect(FormulaCatalog.getParam(settings.formulaParams, index: 4) == 4.5, "zoomed-out value without an override")

        ParameterRangeOverrides.publish([id: ParameterRangeOverride(lower: nil, upper: 6)])
        settings.setManualFormulaParamOverride(index: 4, value: 4.5)
        #expect(FormulaCatalog.getParam(settings.formulaParams, index: 4) == 4.5)
    }

    #if os(macOS)
    @Test("Render settings accept values up to a raised maximum, and no further")
    @MainActor
    func raisedSafetyLimits() {
        defer { ParameterRangeOverrides.publish([:]) }
        func apply() -> RenderSettings {
            let settings = RenderSettings()
            settings.baseFractalIterations = 1_000
            settings.baseMaxRaySteps = 100_000
            settings.colorIterations = 1_000
            settings.boundingShapeRadius = 1_000
            return settings
        }

        ParameterRangeOverrides.publish([:])
        let builtIn = apply()
        #expect(builtIn.baseFractalIterations == 24)
        #expect(builtIn.baseMaxRaySteps == 200)
        #expect(builtIn.colorIterations == 16)
        #expect(builtIn.boundingShapeRadius == 10)

        ParameterRangeOverrides.publish([
            ControlCatalog.iterations.id: .init(lower: nil, upper: 40),
            ControlCatalog.maxRaySteps.id: .init(lower: nil, upper: 400),
            ControlCatalog.colorIterations.id: .init(lower: nil, upper: 32),
            ControlCatalog.boundingShapeRadius.id: .init(lower: nil, upper: 1_000_000),
        ])
        let raised = apply()
        #expect(raised.baseFractalIterations == 40)
        #expect(raised.fractalIterations == 40)
        #expect(raised.baseMaxRaySteps == 400)
        #expect(raised.colorIterations == 32)
        #expect(raised.boundingShapeRadius == 100)
    }
    #endif
}
