//
//  MandelbulbPowerSpecializationTests.swift
//  ThresholdTests
//
//  Pins the single shared rule for when Mandelbulb power is safe to bake into
//  shader function constants.
//

import Testing
@testable import Threshold

@Suite("Mandelbulb power specialization")
struct MandelbulbPowerSpecializationTests {

    @Test("Supported near-integer powers specialize")
    func supportedNearIntegerPowersSpecialize() {
        for power in [2, 3, 4, 5, 6, 8, 10, 12, 16] {
            #expect(FormulaCatalog.specializedMandelbulbPower(rawPower: Float(power) + 0.005) == Int32(power))
        }
    }

    @Test("Unsupported or non-integer powers stay runtime-driven")
    func unsupportedPowersDoNotSpecialize() {
        let powers: [Float] = [1.0, 7.0, 9.0, 11.0, 2.25, 8.02]
        for power in powers {
            #expect(FormulaCatalog.specializedMandelbulbPower(rawPower: power) == nil)
        }
    }

    @Test("Every formula that runs DE_Mandelbulb bakes its power; others never do")
    func bulbFamilyBakesPower() {
        for type in FractalModelType.allCases {
            var params = type.defaultFormulaParams()
            FormulaCatalog.setParam(&params, index: 0, value: 8)
            let baked = FormulaCatalog.specializedMandelbulbPower(fractalType: type, formulaParams: params)
            let isBulb = type == .mandelbulb || type == .mandelbulbJulia || type == .boxFoldMandelbulb
            #expect(baked == (isBulb ? 8 : nil), "\(type)")
            #expect(FormulaCatalog.bakesMandelbulbPower(type) == isBulb)

            // The preset prewarm key must agree with the live identity.
            var preset = FractalPreset(name: "Power \(type)")
            preset.fractalType = type
            preset.formulaParamValues = [8]
            #expect(preset.deriveFunctionConstants().mandelbulbPower == (isBulb ? 8 : nil), "\(type)")
        }
    }
}
