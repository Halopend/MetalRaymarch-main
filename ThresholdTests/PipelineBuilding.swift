@preconcurrency import Metal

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
