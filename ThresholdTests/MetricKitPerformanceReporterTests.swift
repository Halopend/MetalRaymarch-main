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
            weak var released: MetricKitPerformanceReporter?
            do {
                let reporter = MetricKitPerformanceReporter()
                released = reporter
                #expect(reporter.snapshot().payloadCount == 0)
            }
            #expect(released == nil)
        }
        // Time for MetricKit's queue to work through what it was given.
        try await Task.sleep(for: .milliseconds(500))
    }
}
#endif
