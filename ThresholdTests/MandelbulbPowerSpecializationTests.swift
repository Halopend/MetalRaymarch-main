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

            // Only plain Mandelbulb snaps a near-integer power; the Julia and
            // Box-Fold variants keep rendering the runtime value they always did.
            FormulaCatalog.setParam(&params, index: 0, value: 8.005)
            preset.formulaParamValues = [8.005]
            let snapped: Int32? = type == .mandelbulb ? 8 : nil
            #expect(FormulaCatalog.specializedMandelbulbPower(fractalType: type, formulaParams: params) == snapped, "\(type)")
            #expect(preset.deriveFunctionConstants().mandelbulbPower == snapped, "\(type)")
        }
    }

    @Test("A warp-mask miss falls back to a built superset variant, never a narrower one")
    func warpMaskSupersetFallback() {
        let vision = "FT3_FI12_B1_SW1_HF1_N0_Q0_CI8_SI6"
        let mac = { (mask: String) in "FT3_FI12_CI8_B0_SH1_SP0_SW1_HF0_WM\(mask)_PR0_SA1" }
        #expect(WarpMaskPipelineFallback.split(mac("15"))?.mask == 0x15)
        #expect(WarpMaskPipelineFallback.split(vision) == nil)
        // Removing a kind (5 -> 1): the old wider variant stands in.
        #expect(WarpMaskPipelineFallback.supersetKey(of: vision + "_WM1", in: [vision + "_WM5", vision + "_WM4"]) == vision + "_WM5")
        #expect(WarpMaskPipelineFallback.supersetKey(of: mac("1"), in: [mac("5"), mac("7")]) == mac("5"))
        // Adding a kind (1 -> 5): a narrower variant lacks the kernel.
        #expect(WarpMaskPipelineFallback.supersetKey(of: vision + "_WM5", in: [vision + "_WM1", vision + "_WM5"]) == nil)
        // The unmasked variant (every kernel) covers anything, as a last choice.
        #expect(WarpMaskPipelineFallback.supersetKey(of: vision + "_WM5", in: [vision]) == vision)
        #expect(WarpMaskPipelineFallback.supersetKey(of: vision + "_WM1", in: [vision, vision + "_WM3"]) == vision + "_WM3")
        // Any other difference in the key disqualifies.
        #expect(WarpMaskPipelineFallback.supersetKey(of: vision + "_WM1", in: ["FT3_FI13_B1_SW1_HF1_N0_Q0_CI8_SI6_WM5"]) == nil)
        #expect(WarpMaskPipelineFallback.supersetKey(of: mac("1"), in: ["FT3_FI12_CI8_B0_SH1_SP0_SW1_HF0_WM5_PR1_SA1"]) == nil)
    }
}
