//
//  MetricKitPerformanceReporter.swift
//  Threshold
//
//  MetricKit is intentionally an invisible collection seam: Apple delivers
//  aggregate performance/diagnostic payloads to the app when available. We
//  retain only a small bounded set locally and attach it to a report when the
//  user explicitly chooses to share one.
//

import Foundation
import Observation

#if os(macOS)
import MetricKit

@MainActor
@Observable
final class MetricKitPerformanceReporter {
    private(set) var payloadCount = 0
    private(set) var diagnosticCount = 0
    private(set) var lastReceivedAt: Date?

    @ObservationIgnored private var metricPayloadJSON: [Data] = []
    @ObservationIgnored private var diagnosticPayloadJSON: [Data] = []
    private let retentionLimit = 5

    init() {
        MetricKitSubscriber.shared.reporters.add(self)
    }

    func snapshot() -> MetricKitReportSnapshot {
        MetricKitReportSnapshot(
            payloadCount: payloadCount,
            diagnosticCount: diagnosticCount,
            lastReceivedAt: lastReceivedAt,
            metricPayloadJSON: metricPayloadJSON,
            diagnosticPayloadJSON: diagnosticPayloadJSON
        )
    }

    fileprivate func ingestMetrics(_ payloads: [Data]) {
        guard !payloads.isEmpty else { return }
        payloadCount += payloads.count
        lastReceivedAt = Date()
        metricPayloadJSON.append(contentsOf: payloads)
        metricPayloadJSON = Array(metricPayloadJSON.suffix(retentionLimit))
    }

    fileprivate func ingestDiagnostics(_ payloads: [Data]) {
        guard !payloads.isEmpty else { return }
        diagnosticCount += payloads.count
        lastReceivedAt = Date()
        diagnosticPayloadJSON.append(contentsOf: payloads)
        diagnosticPayloadJSON = Array(diagnosticPayloadJSON.suffix(retentionLimit))
    }
}

/// The one object MetricKit knows about, which passes payloads to the live
/// reporters. It is never removed: `MXMetricManager.remove` finishes later on
/// MetricKit's own queue, so a reporter that removed itself in `deinit` was
/// already freed by then, and the app crashed.
@MainActor
private final class MetricKitSubscriber: NSObject, MXMetricManagerSubscriber {
    static let shared = MetricKitSubscriber()

    let reporters = NSHashTable<MetricKitPerformanceReporter>.weakObjects()

    override init() {
        super.init()
        MXMetricManager.shared.add(self)
    }

    nonisolated func didReceive(_ payloads: [MXMetricPayload]) {
        let payloadJSON = payloads.map { $0.jsonRepresentation() }
        Task { @MainActor in
            for reporter in self.reporters.allObjects { reporter.ingestMetrics(payloadJSON) }
        }
    }

    nonisolated func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let payloadJSON = payloads.map { $0.jsonRepresentation() }
        Task { @MainActor in
            for reporter in self.reporters.allObjects { reporter.ingestDiagnostics(payloadJSON) }
        }
    }
}
#else

@MainActor
@Observable
final class MetricKitPerformanceReporter {
    var payloadCount = 0
    var diagnosticCount = 0
    var lastReceivedAt: Date?

    func snapshot() -> MetricKitReportSnapshot { .empty }
}
#endif

