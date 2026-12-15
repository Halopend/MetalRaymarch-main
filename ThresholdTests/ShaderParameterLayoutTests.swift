import Metal
import Testing
@testable import Threshold

@Suite("Captured shader constants")
struct ShaderParameterLayoutTests {
    @Test("Cone coverage retains its benchmark-only specialization while cone marching strength can bake")
    func coneCoverageGate() throws {
        let coverage = try #require(MemoryLayout<Uniforms>.offset(of: \.coneCoverageAAEnabled)) / 4
        let scale = try #require(MemoryLayout<Uniforms>.offset(of: \.coneMarchScale)) / 4
        var uniforms = Uniforms()
        uniforms.coneMarchScale = 0.25
        for enabled: Int32 in [0, 1] {
            uniforms.coneCoverageAAEnabled = enabled
            let words = ShaderParameterLayout.capture(uniforms)
            #expect(words[coverage] == nil)
            #expect(words[scale] == Float(0.25).bitPattern)
        }
    }

    @Test("Scalar bits survive capture, and disagreeing eyes, matrix padding and live inputs stay uniform")
    func nativeLayout() throws {
        var left = Uniforms()
        left.minDistance = -0.0
        left.surfaceEffect.parameters.params.13 = Float(bitPattern: 0xffcaaaab)
        left.formulaParams.rotMatrix1.columns.1 = SIMD3(5, 6, 7)
        left.time = 123
        left.handField.leftHand = SIMD4(1, 2, 3, 1)
        var right = left
        right.formulaParams.rotMatrix1.columns.1.y = 8

        let words = ShaderParameterLayout.capture(left, second: right)
        let distance = try #require(MemoryLayout<Uniforms>.offset(of: \.minDistance)) / 4
        #expect(words[distance] == Float(-0.0).bitPattern)
        let surface = try #require(MemoryLayout<Uniforms>.offset(of: \.surfaceEffect)) / 4
        #expect(words[surface + 13] == 0xffcaaaab)
        let formula = try #require(MemoryLayout<Uniforms>.offset(of: \.formulaParams)) / 4
        let matrix = formula + (try #require(MemoryLayout<FormulaParams>.offset(of: \.rotMatrix1))) / 4
        #expect(Array(words[(matrix + 4)..<(matrix + 8)]) == [Float(5).bitPattern, nil, Float(7).bitPattern, nil])
        let clock = try #require(MemoryLayout<Uniforms>.offset(of: \.time)) / 4
        let hand = try #require(MemoryLayout<Uniforms>.offset(of: \.handField)) / 4
        let palm = try #require(MemoryLayout<HandFieldParams>.offset(of: \.leftHand)) / 4
        #expect(words[clock] == nil && words[hand + palm] == nil)
        #expect(ShaderParameterLayout.capture(left)[matrix + 5] == Float(6).bitPattern)
    }

    @Test("Post shaders drop the blit buffer once every artistic input is baked")
    func blitBufferReflection() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        var params = ViewportBlitParams()
        params.convolution = SIMD4(1, 0.5, 5, 0)
        params.edgeAA = 0.75
        params.setKernel(Array(repeating: 1 / 25, count: 25))
        for pass in [BlitParameterSpecializer.Pass.mono, .stereo] {
            var words = [UInt32?](repeating: nil, count: BlitParameterSpecializer.wordCount)
            params.capture(for: pass, into: &words)
            #expect(words[33] == (pass == .mono ? Float(0.75).bitPattern : nil))
            let complete = words
            words[32] = nil // The final coefficient of a 5x5 kernel is still live.
            for capture in [Array(repeating: nil, count: words.count), words, complete] {
                var tracker = ShaderParameterBakeTracker()
                _ = tracker.update(capture, at: 0)
                let plan = tracker.update(capture, at: 2)
                let descriptor = try BlitParameterSpecializer.makeDescriptor(
                    device: device, format: .rgba16Float, pass: pass, plan: plan
                )
                var reflection: MTLRenderPipelineReflection?
                _ = try device.makeRenderPipelineState(descriptor: descriptor, options: [.bindingInfo],
                                                       reflection: &reflection)
                let bindings = try #require(reflection).fragmentBindings
                let readsBuffer = bindings.contains { $0.type == .buffer && $0.index == 0 && $0.isUsed }
                #expect(readsBuffer == (capture != complete))
            }
        }
    }
}
