#if os(macOS)
import Foundation
import Testing
@testable import Threshold

@MainActor
struct MetricKitPerformanceReporterTests {

    /// MetricKit handles subscriptions later, on its own queue. A reporter
    /// that unsubscribed as it was freed crashed the app there.
    @Test("Releasing reporters leaves nothing for MetricKit to touch")
    func releasingReporters() async throws {
        for _ in 0..<500 {
            #expect(MetricKitPerformanceReporter().snapshot().payloadCount == 0)
        }
        weak var last: MetricKitPerformanceReporter?
        do {
            let reporter = MetricKitPerformanceReporter()
            last = reporter
        }
        // Time for MetricKit's queue to work through what it was given, and
        // for anything still held by an autorelease pool to go.
        try await Task.sleep(for: .milliseconds(500))
        #expect(last == nil)
    }
}
#endif
