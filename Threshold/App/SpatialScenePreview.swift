#if os(visionOS) && SPATIAL_PREVIEWS
import SwiftUI
import simd
@preconcurrency import Metal

struct SpatialScenePreview: View {
    let preset: FractalPreset
    @State private var layers: [SpatialPlot.Lines]?
    @State private var failed = false
    @State private var cutaway = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 14) {
            Text(preset.name).font(.title2.bold())
            if failed {
                Text("The 3D preview could not be generated.")
            } else if let layers {
                if layers.isEmpty {
                    Text("No surface found in the preview volume.")
                } else {
                    let rear = layers[SpatialSurface.Part.rear.rawValue]
                    let front = layers[SpatialSurface.Part.front.rawValue]
                    let section = layers[SpatialSurface.Part.section.rawValue]
                    SpatialPlot(layers: [rear, cutaway ? section : front], yaw: 0.42, tilt: 0.28)
                        .spatialRotation()
                        .frame(width: 360, height: 360)
                        .accessibilityLabel(cutaway ? "Fractal cross-section" : "Fractal surface")
                    if !section.indices.isEmpty {
                        Toggle("Cutaway", isOn: $cutaway)
                            .fixedSize()
                    }
                    Text(cutaway ? "Gold marks the central XY section. Drag to rotate." :
                            "Drag to turn the sampled formula and transform stack.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                ProgressView("Sampling the 3D volume…")
            }
            Button("Done") { dismiss() }
        }
        .padding(32)
        .task(id: preset.id) {
            failed = false
            layers = nil
            cutaway = false
            let settings = RenderSettings()
            preset.apply(to: settings, scope: .session)
            do {
                let model = try await Self.sample(settings.snapshot())
                try Task.checkCancellation()
                layers = model
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }

    private enum PreviewError: Error { case unavailable }

    /// Keep both the Metal work and CPU triangulation off the view's actor.
    nonisolated private static func sample(_ snapshot: RenderSettingsSnapshot) async throws -> [SpatialPlot.Lines] {
        let side = 65, count = side * side * side
        guard let device = MTLCreateSystemDefaultDevice(),
              let library = MetalLibraryCache.bundledDefaultLibrary(device: device)
        else { throw PreviewError.unavailable }
        let fn = try await library.makeFunction(name: "spatialSceneSamples", constantValues: MTLFunctionConstantValues())
        let pipeline = try await device.makeComputePipelineState(function: fn)
        try Task.checkCancellation()
        guard let buffer = device.makeBuffer(length: count * MemoryLayout<Float>.stride, options: .storageModeShared),
              let cmd = device.makeCommandQueue()?.makeCommandBuffer(),
              let encoder = cmd.makeComputeCommandEncoder() else { throw PreviewError.unavailable }

        var stack = snapshot.spaceWarpStack
        var formula = snapshot.formulaParams
        let iterations = snapshot.fractalIterations + Int(snapshot.deIterationMismatch.rounded())
        var info = SIMD4<Int32>(snapshot.fractalType.rawValue, Int32(min(32, max(0, iterations))), Int32(side), 0)
        var precomputed = RenderPrecompute.makePrecomputedFractal(from: snapshot)
        var objects = packedSceneFields(primitives: snapshot.scenePrimitives)
        var domain = SIMD3<Float>(3, snapshot.sphereProjectionEnabled ? snapshot.sphereProjectionBlend : 0,
                                  snapshot.sphereProjectionRadius)
        var toModel = simd_float3x3(snapshot.worldRotation.inverse)
        encoder.setComputePipelineState(pipeline)
        encoder.setBytes(&stack, length: MemoryLayout<SpaceWarpStack>.stride, index: 0)
        encoder.setBuffer(buffer, offset: 0, index: 1)
        encoder.setBytes(&formula, length: MemoryLayout<FormulaParams>.stride, index: 2)
        encoder.setBytes(&info, length: MemoryLayout<SIMD4<Int32>>.stride, index: 3)
        encoder.setBytes(&precomputed, length: MemoryLayout<PrecomputedFractalParams>.stride, index: 4)
        encoder.setBytes(&objects, length: MemoryLayout<SceneFieldParams>.stride, index: 5)
        encoder.setBytes(&domain, length: MemoryLayout<SIMD3<Float>>.stride, index: 6)
        encoder.setBytes(&toModel, length: MemoryLayout<simd_float3x3>.stride, index: 7)
        let width = pipeline.threadExecutionWidth
        encoder.dispatchThreadgroups(.init(width: (count + width - 1) / width, height: 1, depth: 1),
                                     threadsPerThreadgroup: .init(width: width, height: 1, depth: 1))
        encoder.endEncoding()
        let ok = await withCheckedContinuation { continuation in
            cmd.addCompletedHandler { continuation.resume(returning: $0.status == .completed) }
            cmd.commit()
        }
        try Task.checkCancellation()
        guard ok else { throw PreviewError.unavailable }

        // Some estimators are unsigned. Use a small positive level, as in
        // ray marching, so they still have a surface in a discrete volume.
        let values = buffer.contents().bindMemory(to: Float.self, capacity: count)
        let field = Array(UnsafeBufferPointer(start: values, count: count))
        let mesh = try SpatialSurface(samples: field, side: side, level: 0.004 * precomputed.deHitThresholdScale)
        guard mesh.radius > 0, mesh.faces.contains(where: { $0.part != .section }) else { return [] }
        var layers = [SpatialPlot.Lines(color: .systemCyan), SpatialPlot.Lines(color: .systemCyan),
                      SpatialPlot.Lines(color: .systemYellow)]
        let points = mesh.vertices.map { $0 / mesh.radius }
        for face in mesh.faces {
            let i = face.indices, layer = face.part.rawValue
            let a = points[Int(i.x)], b = points[Int(i.y)], c = points[Int(i.z)], d = points[Int(i.w)]
            layers[layer].triangle(a, b, c)
            layers[layer].triangle(a, c, d)
        }
        return layers
    }
}
#endif
