#!/usr/bin/env swift
// Measure the production source-to-first-specialized-pipeline path. Input is
// exported by ShaderCompilationBenchmarkTests; outputs are staged so the source
// synthesis, library front-end, function specialization, generic PSO, and scene
// specialization costs stay visible separately.
import Foundation
import Metal
import CryptoKit

guard CommandLine.arguments.count >= 2 else {
    FileHandle.standardError.write(Data("Expected source directory and optional fixture name / round count.\n".utf8))
    exit(2)
}
guard let device = MTLCreateSystemDefaultDevice() else {
    FileHandle.standardError.write(Data("No default Metal device is available in this process.\n".utf8))
    exit(2)
}
let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let fixture = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "box-fold-mandelbulb"
let rounds = CommandLine.arguments.count > 3 ? Int(CommandLine.arguments[3])! : 3
let sourceURL = root.appendingPathComponent(fixture, isDirectory: true)
    .appendingPathComponent("fragment-explicit.metal")
guard FileManager.default.fileExists(atPath: sourceURL.path) else {
    FileHandle.standardError.write(Data("Missing exported fixture source: \(sourceURL.path). Run the opt-in ShaderCompilationBenchmarkTests exporter first.\n".utf8))
    exit(2)
}
let baseSource = try String(contentsOf: sourceURL, encoding: .utf8)
let synthesisTimes = (try? JSONSerialization.jsonObject(
    with: Data(contentsOf: root.appendingPathComponent("synthesis-times.json")))) as? [String: Double] ?? [:]
let synthesisSeconds = synthesisTimes[fixture + "/fragment-explicit"] ?? 0
let variants = ["cold", "library-warm"]
let colorFormat: MTLPixelFormat = .rgba16Float
let depthFormat: MTLPixelFormat = .depth32Float

func vertexDescriptor() -> MTLVertexDescriptor {
    let d = MTLVertexDescriptor()
    d.attributes[0].format = .float3; d.attributes[0].offset = 0; d.attributes[0].bufferIndex = 0
    d.attributes[1].format = .float2; d.attributes[1].offset = 0; d.attributes[1].bufferIndex = 1
    d.layouts[0].stride = 12; d.layouts[0].stepRate = 1; d.layouts[0].stepFunction = .perVertex
    d.layouts[1].stride = 8; d.layouts[1].stepRate = 1; d.layouts[1].stepFunction = .perVertex
    return d
}

func constants(specialized: Bool) -> MTLFunctionConstantValues {
    let c = MTLFunctionConstantValues()
    func setI(_ value: Int32, _ index: Int) { var v = value; c.setConstantValue(&v, type: .int, index: index) }
    func setB(_ value: Bool, _ index: Int) { var v = value; c.setConstantValue(&v, type: .bool, index: index) }
    // FunctionConstantIndex values from ShaderTypes.h, matching the production
    // generic fallback and scene-specific specialized viewport builder.
    if specialized {
        setI(14, 0); setI(12, 1); setI(1000, 7); setI(12, 9)
        setI(128, 6); setI(1, 4); setI(2, 12)
        for i: Int in [2, 3, 5, 8, 10, 11, 13, 14, 15, 16, 17, 18] { setB(false, i) }
    } else {
        setB(false, 16); setB(false, 18)
    }
    return c
}

func renderPipeline(library: MTLLibrary, specialized: Bool) throws -> (Double, Double) {
    let constantsStart = ProcessInfo.processInfo.systemUptime
    let fragment = try library.makeFunction(name: "fragmentShaderMono", constantValues: constants(specialized: specialized))
    let functionSeconds = ProcessInfo.processInfo.systemUptime - constantsStart
    let descriptor = MTLRenderPipelineDescriptor()
    descriptor.vertexFunction = library.makeFunction(name: "screenshotVertexShader")
    descriptor.fragmentFunction = fragment
    descriptor.vertexDescriptor = vertexDescriptor()
    descriptor.colorAttachments[0].pixelFormat = colorFormat
    descriptor.depthAttachmentPixelFormat = depthFormat
    descriptor.rasterSampleCount = 1
    let pipelineStart = ProcessInfo.processInfo.systemUptime
    _ = try device.makeRenderPipelineState(descriptor: descriptor)
    return (functionSeconds, ProcessInfo.processInfo.systemUptime - pipelineStart)
}

var samples: [[String: Any]] = []
let nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "")
for round in 0..<rounds {
    // Identical per-round numerical source; distinct across rounds.
    let salt = String(format: "%.9ff", Double.random(in: 0.00001...0.0009))
    let source = baseSource.replacingOccurrences(of: "THRESHOLD_BENCHMARK_SALT", with: salt)
        .replacingOccurrences(of: "benchmark.box-fold-mandelbulb", with: "benchmark.box-fold-mandelbulb.\(nonce).\(round)")
    for variant in variants {
        let libraryStart = ProcessInfo.processInfo.systemUptime
        let lib = try device.makeLibrary(source: source, options: MTLCompileOptions())
        let librarySeconds = ProcessInfo.processInfo.systemUptime - libraryStart
        let generic = try renderPipeline(library: lib, specialized: false)
        let specialized = try renderPipeline(library: lib, specialized: true)
        samples.append([
            "formula": fixture, "round": round, "variant": variant, "salt": salt,
            "sourceSynthesisSeconds": synthesisSeconds, "librarySeconds": librarySeconds,
            "genericFunctionSeconds": generic.0, "genericPipelineSeconds": generic.1,
            "specializedFunctionSeconds": specialized.0, "specializedPipelineSeconds": specialized.1,
            "firstSpecializedFrameSeconds": synthesisSeconds + librarySeconds + generic.0 + generic.1 + specialized.0 + specialized.1,
            "sourceSHA256": SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
        ])
        FileHandle.standardError.write(Data("\(fixture) \(variant) round \(round): lib \(librarySeconds)s, generic PSO \(generic.1)s, specialized PSO \(specialized.1)s\n".utf8))
    }
}
let report: [String: Any] = [
    "device": device.name,
    "os": ProcessInfo.processInfo.operatingSystemVersionString,
    "fixture": fixture,
    "rounds": rounds,
    "samples": samples,
    "method": "Production-synthesized fragment profile; measured source synthesis separately, then library compilation, production-equivalent generic fallback function/PSO creation, and specialized function/PSO creation. Per-round source salts avoid identical AIR; all variants in a round share one salt. No binary archive is attached, isolating a cold pipeline-cache miss. The library-warm variant compiles the same source immediately again to quantify the library cache, but still creates both PSOs. This models the synchronous generic pipeline needed for activation plus the first specialized frame; it does not present a drawable or measure GPU rendering."
]
print(String(data: try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]), encoding: .utf8)!)
