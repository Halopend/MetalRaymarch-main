#!/usr/bin/env swift
//
//  check_tiled_raymarch.swift
//
//  Compiles the tiled raymarcher (Threshold/Rendering/Shaders/Tiled/TiledRaymarcher.h)
//  with the bundled scene-function example outside the app, renders it, and
//  reports compile errors, GPU time and a PNG. Composition mirrors
//  TiledRaymarchCompiler.composedSource; keep the two in step.
//
//  Usage, from the repository root:
//      swift Scripts/check_tiled_raymarch.swift [width height]
//  Output: .build/tiled-check.png
//

import CoreGraphics
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

func fail(_ message: String) -> Never {
    print("FAIL: \(message)")
    exit(1)
}

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let arguments = CommandLine.arguments.dropFirst().compactMap { Int($0) }
let width = arguments.count >= 2 ? arguments[0] : 1920
let height = arguments.count >= 2 ? arguments[1] : 1080

// MARK: Source

let marker = "//@@USER_FUNCTION@@"
guard let template = try? String(contentsOf: root.appendingPathComponent(
    "Threshold/Rendering/Shaders/Tiled/TiledRaymarcher.h"), encoding: .utf8) else {
    fail("cannot read TiledRaymarcher.h")
}
guard let markerRange = template.range(of: marker) else { fail("template has no \(marker) line") }

let exampleURL = root.appendingPathComponent("Threshold/Examples/Formulas/Tiled Mandelbulb.threshfx")
guard let exampleData = try? Data(contentsOf: exampleURL),
      let container = try? JSONSerialization.jsonObject(with: exampleData) as? [String: Any],
      let formula = container["formula"] as? [String: Any],
      let userSource = formula["metalSource"] as? String else {
    fail("cannot read \(exampleURL.lastPathComponent)")
}
let contract = formula["shaderContract"] as? [String: Any]
let options = contract?["sceneFunction"] as? [String: Any]
let boundsRadius = (options?["boundsRadius"] as? NSNumber)?.floatValue ?? 3.0
let stepScale = (options?["stepScale"] as? NSNumber)?.floatValue ?? 0.95

var source = "#define RM_BOUNDS_RADIUS \(boundsRadius)f\n#define RM_STEP_SCALE \(stepScale)f\n\n"
if userSource.contains("float3 sceneColor(") { source += "#define RM_USER_COLOR 1\n" }
source += String(template[..<markerRange.lowerBound])
source += "\n#line 1 \"scene_function.metal\"\n" + userSource
source += "\n#line 1 \"tiled_engine.metal\"\n" + String(template[markerRange.upperBound...])

// MARK: Compile

guard let device = MTLCreateSystemDefaultDevice() else { fail("no Metal device") }
print("Device: \(device.name)")

let compileStart = Date()
let library: MTLLibrary
do {
    library = try device.makeLibrary(source: source, options: nil)
} catch {
    print("COMPILE ERROR:\n\((error as NSError).localizedDescription)")
    exit(1)
}
guard let kernel = library.makeFunction(name: "rm_tiled_raymarch") else { fail("rm_tiled_raymarch missing") }
let descriptor = MTLComputePipelineDescriptor()
descriptor.computeFunction = kernel
descriptor.threadGroupSizeIsMultipleOfThreadExecutionWidth = true
let pipeline: MTLComputePipelineState
do {
    pipeline = try device.makeComputePipelineState(descriptor: descriptor, options: [], reflection: nil)
} catch {
    print("PIPELINE ERROR:\n\((error as NSError).localizedDescription)")
    exit(1)
}
print(String(format: "Compiled in %.2f s. maxTotalThreadsPerThreadgroup=%d threadExecutionWidth=%d",
             Date().timeIntervalSince(compileStart), pipeline.maxTotalThreadsPerThreadgroup,
             pipeline.threadExecutionWidth))
guard pipeline.maxTotalThreadsPerThreadgroup >= 64 else { fail("fewer than 64 threads per threadgroup") }

// MARK: Uniforms (CommonUniforms in TiledRaymarcher.h: 41 four-byte fields)

var uniforms = Data()
func floats(_ values: Float...) { for var value in values { withUnsafeBytes(of: &value) { uniforms.append(contentsOf: $0) } } }
func ints(_ values: Int32...) { for var value in values { withUnsafeBytes(of: &value) { uniforms.append(contentsOf: $0) } } }
let tanHalfFov = Float(tan(Double.pi / 6))
let hitThreshold: Float = 0.5 * (2 * tanHalfFov / Float(height)) * 1.5
floats(0, 0, 3, 0)              // cameraPosition, pad
floats(0, 0, -1, 0)             // cameraForward, pad
floats(1, 0, 0, 0)              // cameraRight, pad
floats(0, 1, 0, 0)              // cameraUp, pad
floats(2, 1.5, 2, 0)            // lightPosition, pad
floats(1, 1, 1, 1)              // lightColor, lightIntensity
floats(0.25)                    // ambientIntensity
ints(8, 128)                    // maxIterations, maxSteps
floats(hitThreshold, 12, 2)     // minDistance, maxDistance, bailoutRadius
floats(0, 0, 0)                 // backgroundColor
ints(0, 1, 1)                   // colorScheme, enableShadows, enableAmbientOcclusion
floats(16, 0, tanHalfFov, Float(width) / Float(height), 0)   // shadowSoftness, time, tanHalfFov, aspectRatio, pad
guard uniforms.count == 164 else { fail("uniform packing is \(uniforms.count) bytes, expected 164") }

var params = [Float](repeating: 0, count: 16)
params[0] = 8

// MARK: Render

let textureDescriptor = MTLTextureDescriptor.texture2DDescriptor(
    pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
textureDescriptor.usage = [.shaderWrite, .shaderRead]
textureDescriptor.storageMode = .shared
guard let output = device.makeTexture(descriptor: textureDescriptor),
      let queue = device.makeCommandQueue() else { fail("cannot create texture or queue") }

var times: [Double] = []
for _ in 0..<12 {
    guard let commandBuffer = queue.makeCommandBuffer(),
          let encoder = commandBuffer.makeComputeCommandEncoder() else { fail("cannot encode") }
    encoder.setComputePipelineState(pipeline)
    encoder.setTexture(output, index: 0)
    uniforms.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 0) }
    params.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 1) }
    encoder.dispatchThreadgroups(MTLSize(width: (width + 7) / 8, height: (height + 7) / 8, depth: 1),
                                 threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
    encoder.endEncoding()
    commandBuffer.commit()
    commandBuffer.waitUntilCompleted()
    if let error = commandBuffer.error { fail("command buffer: \(error.localizedDescription)") }
    times.append((commandBuffer.gpuEndTime - commandBuffer.gpuStartTime) * 1000)
}
let warm = times.dropFirst(2).sorted()
print(String(format: "GPU ms at %dx%d over %d frames: min %.2f  median %.2f  max %.2f",
             width, height, warm.count, warm.first ?? 0, warm[warm.count / 2], warm.last ?? 0))

var pixels = [UInt8](repeating: 0, count: width * height * 4)
pixels.withUnsafeMutableBytes {
    output.getBytes($0.baseAddress!, bytesPerRow: width * 4,
                    from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
}
func pixel(_ x: Int, _ y: Int) -> [UInt8] { Array(pixels[(y * width + x) * 4 ..< (y * width + x) * 4 + 4]) }
var lit = 0
for index in stride(from: 0, to: pixels.count, by: 4) where pixels[index] > 0 || pixels[index + 1] > 0 || pixels[index + 2] > 0 {
    lit += 1
}
print("Corner pixel \(pixel(0, 0)), centre pixel \(pixel(width / 2, height / 2)), lit pixels \(lit) of \(width * height)")

let outputURL = root.appendingPathComponent(".build/tiled-check.png")
try? FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
let provider = CGDataProvider(data: Data(pixels) as CFData)!
let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
if let destination = CGImageDestinationCreateWithURL(outputURL as CFURL, UTType.png.identifier as CFString, 1, nil) {
    CGImageDestinationAddImage(destination, image, nil)
    print(CGImageDestinationFinalize(destination) ? "Wrote \(outputURL.path)" : "Could not write the PNG")
}
print(lit > 0 ? "OK" : "FAIL: nothing was drawn")
