import Foundation
import Metal
import simd
import Testing
@testable import Threshold

@Suite("Simple lighting and web scene compatibility")
struct SimpleLightingTests {
    @Test func modeAndUniformsRemainCompatible() throws {
        #expect(try JSONDecoder().decode(LightingMode.self, from: Data("\"simple\"".utf8)) == .simple)
        #expect(try JSONDecoder().decode(LightingMode.self, from: Data("\"static\"".utf8)) == .staticLight)
        #expect(try JSONDecoder().decode(LightingMode.self, from: Data("3".utf8)) == .visualizer)
        #expect(MemoryLayout<PrecomputedLighting>.stride == 64)
        for mode in LightingMode.allCases {
            let lighting = RenderPrecompute.makePrecomputedLighting(time: 10, lightingMode: mode, audioLevel: 1)
            #expect(lighting.surfaceLighting.x == (mode == .simple ? 1 : 0))
            #expect(lighting.surfaceLighting.y == 0.16)
        }
    }

    @MainActor
    @Test func webSceneFieldsDecodeApplyAndPersist() throws {
        for (type, name) in [(FractalModelType.mandelbulb, "mandelbulb"), (.mandelbox, "mandelbox"), (.theliPseudoKleinian, "theliPseudoKleinian")] {
            let parameters: [Float] = name == "theliPseudoKleinian"
                ? [1.23, 1, 1, 1, 0.1, 0, 0, 0.002, 0, 0.2, 0, 2, 2.8, 1, 1, 1]
                : name == "mandelbox" ? [0.8, 1.2, 0.4] : [9, 4, 1, 0, 0.3]
            let document: [String: Any] = [
                "id": UUID().uuidString, "name": "Web bridge test", "createdAt": "2026-11-11T00:00:00Z",
                "fractalType": name, "formulaParamValues": parameters,
                "fractalIterations": 12, "maxRaySteps": 192, "lightingMode": "simple",
                "fractalScale": -2.0, "foldingLimit": 1.2, "sphereRadius": 0.4,
                "thresholdWeb": ["version": 1, "formula": name]
            ]
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let preset = try SceneFileCodec.decode(FractalPreset.self,
                from: JSONSerialization.data(withJSONObject: document), decoder: decoder)
            let settings = RenderSettings()
            preset.apply(to: settings)
            #expect(settings.fractalType == type)
            #expect(settings.lightingMode == .simple)
            #expect(settings.baseFractalIterations == 12)
            #expect(settings.baseMaxRaySteps == 192)
            for (index, expected) in parameters.enumerated() {
                #expect(abs(FormulaCatalog.getParam(settings.formulaParams, index: index) - expected) < 1e-6)
            }
            if type == .mandelbox {
                #expect(settings.fractalScale == -2)
                #expect(abs(settings.foldingLimit - 1.2) < 1e-6)
            }
            let saved = FractalPreset.fromSettings(settings, name: "Saved again")
            let reloaded = try JSONDecoder().decode(FractalPreset.self, from: JSONEncoder().encode(saved))
            #expect(reloaded.lightingMode == .simple)
        }
    }

    @Test func metalSurfaceMatchesBrowserEquation() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let fullHeader = try String(contentsOf: root.appendingPathComponent("Threshold/Rendering/Shaders/Rendering/SimpleLighting.h"), encoding: .utf8)
        let header = String(fullHeader.components(separatedBy: "struct SurfaceInput")[0]) + "\n#endif\n"
        let source = "#include <metal_stdlib>\nusing namespace metal;\n#define FORCE_INLINE inline\n" + header + """

        kernel void checkSimple(device float4* output [[buffer(0)]], uint index [[thread_position_in_grid]]) {
            float3 normal = index == 0 ? normalize(float3(-0.5, 0.8, 0.7)) : float3(0, -1, 0);
            output[index] = float4(float3(ShadeSimpleSurface(float3(0, float(index), 0), normal, 0.16)), 1);
        }
        """
        let library = try device.makeLibrary(source: source, options: nil)
        let pipeline = try device.makeComputePipelineState(function: #require(library.makeFunction(name: "checkSimple")))
        let buffer = try #require(device.makeBuffer(length: MemoryLayout<SIMD4<Float>>.stride * 2, options: .storageModeShared))
        let queue = try #require(device.makeCommandQueue())
        let command = try #require(queue.makeCommandBuffer())
        let encoder = try #require(command.makeComputeCommandEncoder())
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(buffer, offset: 0, index: 0)
        encoder.dispatchThreads(MTLSize(width: 2, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 2, height: 1, depth: 1))
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        #expect(command.status == .completed)
        let output = buffer.contents().bindMemory(to: SIMD4<Float>.self, capacity: 2)
        for index in 0..<2 {
            let brightness: Float = index == 0 ? 1 : 0.16
            for (channel, phase) in [Float(0), 0.33, 0.67].enumerated() {
                let palette: Float = 0.53 + 0.38 * cos(6.2831853 * (0.57 + 0.22 * Float(index) + phase))
                #expect(abs(output[index][channel] - sqrt(palette * brightness)) < 0.001)
            }
        }
    }
}
