@preconcurrency import Metal
@testable import Threshold

extension MTLDevice {
    // Tests build pipelines with Metal's blocking calls. When a GPU cannot build
    // one, GitHub's virtual GPU among them, the async calls may never return: the
    // driver drops the completion handler, and the test run waits until the job's
    // time limit. The blocking calls throw instead, so the test fails by name.
    func buildPipeline(function: MTLFunction) throws -> MTLComputePipelineState {
        try makeComputePipelineState(function: function)
    }

    func buildPipeline(descriptor: MTLRenderPipelineDescriptor) throws -> MTLRenderPipelineState {
        try makeRenderPipelineState(descriptor: descriptor)
    }
}

extension MTLFunctionConstantValues {
    /// What the app compiles in for a scene without placed primitives or tracked
    /// hands. `warpOps` holds every transform the scene uses and `type` its one
    /// fractal type; leave either out when a test needs them all. A shader with
    /// nothing compiled in holds every feature, and GitHub's virtual GPU can no
    /// longer build one that large.
    static func scene(warpOps: [SpaceWarpOpValue]? = nil, type: FractalModelType? = nil) -> MTLFunctionConstantValues {
        let constants = MTLFunctionConstantValues()
        func set(_ value: Bool, _ index: FunctionConstantIndex) {
            var value = value
            constants.setConstantValue(&value, type: .bool, index: index.rawValue)
        }
        func set(_ value: Int32, _ index: FunctionConstantIndex) {
            var value = value
            constants.setConstantValue(&value, type: .int, index: index.rawValue)
        }
        set(false, .hasHandField)
        set(false, .hasScenePrimitives)
        if let warpOps {
            let mask = spaceWarpTypeMask(warpOps)
            set(mask != 0, .hasSpaceWarp)
            set(mask, .warpTypeMask)
        }
        if let type { set(type.rawValue, .fractalType) }
        return constants
    }
}
