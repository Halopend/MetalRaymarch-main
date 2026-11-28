import Testing
@testable import Threshold

@Suite("Microphone recovery")
struct MicrophoneRecoveryPolicyTests {
    @Test("Session notification storms leave a healthy microphone running")
    func healthyNotificationStorm() {
        var policy = MicrophoneRecoveryPolicy()
        for event in 0..<20 {
            let change = 100.0 + Double(event) * 0.2
            #expect(policy.decision(at: change + 0.5, changeTime: change,
                engineIsRunning: true, lastSampleTime: change + 0.45) == .keepRunning)
        }
        // Harmless notifications must not consume the real recovery budget.
        #expect(policy.decision(at: 105, changeTime: 104.5,
            engineIsRunning: false, lastSampleTime: 104) == .restart)
    }

    @Test("A stopped engine restarts even if its last buffer is recent")
    func stoppedEngine() {
        var policy = MicrophoneRecoveryPolicy()
        #expect(policy.decision(at: 101, changeTime: 100.5,
            engineIsRunning: false, lastSampleTime: 100.9) == .restart)
    }

    @Test("An old-route buffer does not prove the new route is capturing")
    func noSamplesAfterChange() {
        var policy = MicrophoneRecoveryPolicy()
        #expect(policy.decision(at: 101, changeTime: 100.5,
            engineIsRunning: true, lastSampleTime: 100.4) == .restart)
    }

    @Test("A running engine with stale post-change samples still needs recovery")
    func stalledTap() {
        var policy = MicrophoneRecoveryPolicy()
        #expect(policy.decision(at: 103, changeTime: 100,
            engineIsRunning: true, lastSampleTime: 100.5) == .restart)
    }

    @Test("Repeated actual capture stalls retain a bounded recovery budget")
    func repeatedStallsStop() {
        var policy = MicrophoneRecoveryPolicy()
        for attempt in 0..<3 {
            let now = 100.0 + Double(attempt)
            #expect(policy.decision(at: now, changeTime: now - 0.5,
                engineIsRunning: false, lastSampleTime: 0) == .restart)
        }
        #expect(policy.decision(at: 103, changeTime: 102.5,
            engineIsRunning: false, lastSampleTime: 0) == .stop)
    }

    @Test("Confirmed live audio clears earlier failed recoveries")
    func resumedSamplesResetBudget() {
        var policy = MicrophoneRecoveryPolicy()
        for attempt in 0..<3 {
            let now = 100.0 + Double(attempt)
            _ = policy.decision(at: now, changeTime: now - 0.5,
                engineIsRunning: false, lastSampleTime: 0)
        }
        #expect(policy.decision(at: 103, changeTime: 102.5,
            engineIsRunning: true, lastSampleTime: 102.9) == .keepRunning)
        #expect(policy.decision(at: 104, changeTime: 103.5,
            engineIsRunning: false, lastSampleTime: 102.9) == .restart)
    }

    @Test("Pressing Start again gets a fresh recovery budget")
    func explicitStartResetsBudget() {
        var policy = MicrophoneRecoveryPolicy()
        for attempt in 0..<4 {
            let now = 100.0 + Double(attempt)
            _ = policy.decision(at: now, changeTime: now - 0.5,
                engineIsRunning: false, lastSampleTime: 0)
        }
        policy.reset()
        #expect(policy.decision(at: 104, changeTime: 103.5,
            engineIsRunning: false, lastSampleTime: 0) == .restart)
    }

    @Test("Unrelated later route changes do not inherit an expired budget")
    func oldAttemptsExpire() {
        var policy = MicrophoneRecoveryPolicy()
        for attempt in 0..<3 {
            let now = 100.0 + Double(attempt)
            _ = policy.decision(at: now, changeTime: now - 0.5,
                engineIsRunning: false, lastSampleTime: 0)
        }
        #expect(policy.decision(at: 113, changeTime: 112.5,
            engineIsRunning: false, lastSampleTime: 0) == .restart)
    }
}
