@preconcurrency import CompositorServices
import Foundation

// The 256 byte aligned size of our uniform structure
let alignedUniformsSize = (MemoryLayout<UniformsArray>.size + 0xFF) & -0x100

// Two slots allow CPU encoding to overlap GPU execution. FrameSlotPool returns
// a slot only after its GPU work and CPU readback finish. Keep this bound while
// measuring throughput and input latency on Vision Pro; reprojection does not
// remove latency in application state. Mac has a separate resource ring.
let maxBuffersInFlight = 2

enum RendererError: Error {
    case badVertexDescriptor
}

extension LayerRenderer.Clock.Instant.Duration {
    var timeInterval: TimeInterval {
        let nanoseconds = TimeInterval(components.attoseconds / 1_000_000_000)
        return TimeInterval(components.seconds) + (nanoseconds / TimeInterval(NSEC_PER_SEC))
    }
}
