//
//  SystemAudioTapCaptureSource.swift
//  Threshold
//
//  macOS "System Audio" source: a Core Audio process tap on the whole system
//  mix (minus Threshold's own output), read through a private aggregate device.
//
//  Only levels are derived from the audio. Samples are analysed in memory by
//  `AudioAnalysisCore` and never recorded, stored, or sent anywhere.
//
//  Requirements: `NSAudioCaptureUsageDescription` in Info.plist. No entitlement
//  beyond the App Sandbox is needed; macOS shows its own "System Audio
//  Recording" prompt the first time the aggregate device starts.
//

#if os(macOS)

import AppKit
import AVFoundation
import Accelerate
import CoreAudio
import Foundation
import Observation
import Synchronization

// MARK: - Core Audio session

enum SystemAudioTapError: Error, Equatable {
    case tapCreationFailed(OSStatus)
    case unsupportedFormat
    case aggregateCreationFailed(OSStatus)
    case ioProcFailed(OSStatus)
    case startFailed(OSStatus)

    var userMessage: String {
        switch self {
        case .tapCreationFailed, .aggregateCreationFailed, .ioProcFailed, .startFailed:
            return String(localized: "System audio could not be started. Try again, or restart Threshold if it keeps failing.")
        case .unsupportedFormat:
            return String(localized: "System audio is in a format Threshold cannot analyze.")
        }
    }
}

/// Owns the tap, the private aggregate device, and its IO proc. Every HAL call
/// runs on one serial queue because they can block on coreaudiod; the IO block
/// runs on its own queue and only touches the analysis core and two atomics.
final class SystemAudioTapSession: @unchecked Sendable {
    private let controlQueue = DispatchQueue(label: "com.threshold.system-audio-tap.control")
    private static let controlQueueKey = DispatchSpecificKey<Bool>()
    private let ioQueue = DispatchQueue(label: "com.threshold.system-audio-tap.io", qos: .userInteractive)

    // Guarded by `controlQueue`.
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var listeningForOutputDevice = false
    private var listeningTapID = AudioObjectID(kAudioObjectUnknown)
    private var core: AudioAnalysisCore?

    /// Counters written by the IO block. Atomics are not copyable, so they
    /// live in a reference type the block can capture.
    private final class Stats: Sendable {
        /// Number of IO callbacks delivered since the session was created.
        let callbackCount = Atomic<UInt64>(0)
        /// Uptime of the most recent callback that carried a non-zero sample.
        let lastSignalTime = Atomic<TimeInterval>(0)
    }
    private let stats = Stats()

    init() {
        controlQueue.setSpecific(key: Self.controlQueueKey, value: true)
    }

    var deliveredCallbackCount: UInt64 { stats.callbackCount.load(ordering: .relaxed) }
    var latestSignalTime: TimeInterval { stats.lastSignalTime.load(ordering: .relaxed) }

    enum RebuildOutcome: Equatable, Sendable {
        case rebuilt
        /// Nothing else was playing, so the existing tap was left alone.
        case skipped
        case failed
    }

    /// Called on an arbitrary thread when the default output device or the
    /// tap's stream format changes. The owner should rebuild.
    var onConfigurationChanged: (@Sendable () -> Void)?

    func start(core: AudioAnalysisCore) async -> Result<Void, SystemAudioTapError> {
        await withCheckedContinuation { continuation in
            controlQueue.async {
                self.teardownLocked()
                self.core = core
                // A fresh run must not inherit the previous run's counters.
                self.stats.callbackCount.store(0, ordering: .relaxed)
                self.stats.lastSignalTime.store(0, ordering: .relaxed)
                let result = self.buildLocked(core: core)
                if case .failure = result { self.teardownLocked() }
                continuation.resume(returning: result)
            }
        }
    }

    func stop() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            controlQueue.async {
                self.teardownLocked()
                // Deactivated here, on the control queue, so it is ordered
                // against the next start's activate and cannot land after it.
                self.core?.deactivate()
                self.core = nil
                continuation.resume()
            }
        }
    }

    /// Destroys and recreates the tap and aggregate device. With
    /// `onlyIfOtherAudioIsPlaying` the rebuild is skipped while no other
    /// process is running audio output, since silence is then expected.
    func rebuild(onlyIfOtherAudioIsPlaying: Bool) async -> RebuildOutcome {
        await withCheckedContinuation { continuation in
            controlQueue.async {
                guard let core = self.core else {
                    continuation.resume(returning: .failed)
                    return
                }
                if onlyIfOtherAudioIsPlaying, !Self.anotherProcessIsRunningOutput() {
                    continuation.resume(returning: .skipped)
                    return
                }
                self.teardownLocked()
                if case .failure = self.buildLocked(core: core) {
                    self.teardownLocked()
                    continuation.resume(returning: .failed)
                } else {
                    continuation.resume(returning: .rebuilt)
                }
            }
        }
    }

    // MARK: Build / teardown (controlQueue)

    private func buildLocked(core: AudioAnalysisCore) -> Result<Void, SystemAudioTapError> {
        // Whole-system stereo mixdown, minus our own output so Threshold can
        // never react to sound it produced itself.
        let excluded = Self.ownProcessObject().map { [$0] } ?? []
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: excluded)
        description.name = "Threshold System Audio"
        description.isPrivate = true
        description.muteBehavior = .unmuted

        var newTap = AudioObjectID(kAudioObjectUnknown)
        var status = AudioHardwareCreateProcessTap(description, &newTap)
        guard status == noErr, newTap != kAudioObjectUnknown else {
            return .failure(.tapCreationFailed(status))
        }
        tapID = newTap

        var streamDescription = AudioStreamBasicDescription()
        var address = Self.address(kAudioTapPropertyFormat)
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        status = AudioObjectGetPropertyData(newTap, &address, 0, nil, &size, &streamDescription)
        guard status == noErr,
              let format = AVAudioFormat(streamDescription: &streamDescription),
              format.commonFormat == .pcmFormatFloat32 else {
            return .failure(.unsupportedFormat)
        }

        // The aggregate holds the tap and nothing else. Adding the output
        // device as a sub-device would also expose that device's own input
        // streams (a headset microphone, an interface's inputs) in the IO
        // buffer list, where they could be mistaken for the tap.
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Threshold System Audio",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: description.uuid.uuidString,
                kAudioSubTapDriftCompensationKey: true,
            ]],
        ]
        var newAggregate = AudioObjectID(kAudioObjectUnknown)
        status = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &newAggregate)
        guard status == noErr, newAggregate != kAudioObjectUnknown else {
            return .failure(.aggregateCreationFailed(status))
        }
        aggregateID = newAggregate

        core.activate(sampleRate: Float(format.sampleRate))

        let stats = stats
        var newProc: AudioDeviceIOProcID?
        status = AudioDeviceCreateIOProcIDWithBlock(&newProc, newAggregate, ioQueue) { _, inputData, _, _, _ in
            stats.callbackCount.add(1, ordering: .relaxed)
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
            var hasSignal = false
            for buffer in buffers {
                guard let data = buffer.mData, buffer.mDataByteSize >= 4 else { continue }
                var peak: Float = 0
                vDSP_maxmgv(data.assumingMemoryBound(to: Float.self), 1, &peak,
                            vDSP_Length(Int(buffer.mDataByteSize) / MemoryLayout<Float>.size))
                if peak > 0 {
                    hasSignal = true
                    break
                }
            }
            if hasSignal {
                stats.lastSignalTime.store(ProcessInfo.processInfo.systemUptime, ordering: .relaxed)
            }
            // The buffer list is only valid for this callback; `ingest` reads
            // it synchronously and keeps no reference.
            if let pcm = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: inputData, deallocator: nil) {
                core.ingest(pcm)
            }
        }
        guard status == noErr, let newProc else {
            return .failure(.ioProcFailed(status))
        }
        ioProcID = newProc

        // The first start is what makes macOS show the System Audio Recording
        // prompt. It returns noErr whether or not the user allows it.
        status = AudioDeviceStart(newAggregate, newProc)
        guard status == noErr else {
            return .failure(.startFailed(status))
        }

        installListenersLocked()
        return .success(())
    }

    private func teardownLocked() {
        removeListenersLocked()
        if aggregateID != kAudioObjectUnknown {
            if let ioProcID {
                AudioDeviceStop(aggregateID, ioProcID)
                AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        ioProcID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
        }
        tapID = AudioObjectID(kAudioObjectUnknown)
        // Let an in-flight IO block finish before the caller reuses the core.
        ioQueue.sync {}
    }

    // Listeners use the C-function API with a client-data pointer. The block
    // API cannot be paired from Swift: each call bridges the closure to a new
    // block object, so the remove never matches and listeners pile up.

    private static let configurationListener: AudioObjectPropertyListenerProc = { _, _, _, clientData in
        guard let clientData else { return noErr }
        let session = Unmanaged<SystemAudioTapSession>.fromOpaque(clientData).takeUnretainedValue()
        session.onConfigurationChanged?()
        return noErr
    }

    private func installListenersLocked() {
        let clientData = Unmanaged.passUnretained(self).toOpaque()
        if !listeningForOutputDevice {
            var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
            listeningForOutputDevice = AudioObjectAddPropertyListener(
                AudioObjectID(kAudioObjectSystemObject), &address, Self.configurationListener, clientData) == noErr
        }
        if listeningTapID == kAudioObjectUnknown, tapID != kAudioObjectUnknown {
            // The tap's format follows the output device's sample rate.
            var address = Self.address(kAudioTapPropertyFormat)
            if AudioObjectAddPropertyListener(tapID, &address, Self.configurationListener, clientData) == noErr {
                listeningTapID = tapID
            }
        }
    }

    private func removeListenersLocked() {
        let clientData = Unmanaged.passUnretained(self).toOpaque()
        if listeningForOutputDevice {
            var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
            AudioObjectRemovePropertyListener(
                AudioObjectID(kAudioObjectSystemObject), &address, Self.configurationListener, clientData)
            listeningForOutputDevice = false
        }
        if listeningTapID != kAudioObjectUnknown {
            var address = Self.address(kAudioTapPropertyFormat)
            AudioObjectRemovePropertyListener(listeningTapID, &address, Self.configurationListener, clientData)
            listeningTapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    deinit {
        // `stop()` normally runs first; this covers an owner that is released
        // while capture is live, so no listener outlives the session.
        // The last reference can be dropped by a block finishing on the
        // control queue itself, where a sync dispatch would deadlock.
        if DispatchQueue.getSpecific(key: Self.controlQueueKey) == true {
            teardownLocked()
        } else {
            controlQueue.sync { teardownLocked() }
        }
    }

    // MARK: HAL helpers

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector,
                                   mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    /// The HAL process object for this app, or nil when the app has not
    /// registered with the audio server yet (it has made no sound).
    private static func ownProcessObject() -> AudioObjectID? {
        var pid = getpid()
        var object = AudioObjectID(kAudioObjectUnknown)
        var address = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address,
            UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        guard status == noErr, object != kAudioObjectUnknown else { return nil }
        return object
    }

    private static func anotherProcessIsRunningOutput() -> Bool {
        var address = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return false }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &objects) == noErr else { return false }
        let own = ownProcessObject()
        for object in objects where object != own {
            var running: UInt32 = 0
            var runningAddress = Self.address(kAudioProcessPropertyIsRunningOutput)
            var runningSize = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(object, &runningAddress, 0, nil, &runningSize, &running) == noErr,
               running != 0 {
                return true
            }
        }
        return false
    }
}

// MARK: - Silence watchdog

/// Decides what to do when the tap is delivering callbacks that contain only
/// zeros. That has three causes that look identical from the samples alone:
/// the user declined System Audio Recording, a stalled tap (fixed by
/// rebuilding it), or genuine silence. Pure value type so it is unit-testable.
struct SystemAudioSilenceWatchdog: Equatable {
    enum Action: Equatable {
        case none
        case rebuild
        case showPermissionHint
        case clearHint
    }

    static let silenceBeforeRebuild: TimeInterval = 4
    static let maxRebuildsPerSilence = 2

    private(set) var hasHeardSignal = false
    private(set) var rebuildsThisSilence = 0
    private var referenceTime: TimeInterval
    private var lastCallbackCount: UInt64 = 0
    private var lastSignalTime: TimeInterval = 0

    init(startedAt: TimeInterval) {
        referenceTime = startedAt
    }

    /// Call after a rebuild finishes so the silence clock restarts.
    mutating func didRebuild(at now: TimeInterval) {
        rebuildsThisSilence += 1
        referenceTime = now
    }

    /// Call when a rebuild was skipped because nothing else was playing. The
    /// silence is expected, so it does not use up the rebuild budget.
    mutating func didSkipRebuild(at now: TimeInterval) {
        referenceTime = now
    }

    mutating func evaluate(callbackCount: UInt64, signalTime: TimeInterval, now: TimeInterval) -> Action {
        let callbacksFlowing = callbackCount != lastCallbackCount
        lastCallbackCount = callbackCount

        if signalTime > lastSignalTime {
            lastSignalTime = signalTime
            let wasFirst = !hasHeardSignal || rebuildsThisSilence > 0
            hasHeardSignal = true
            rebuildsThisSilence = 0
            return wasFirst ? .clearHint : .none
        }

        // No callbacks at all means the output device is idle: nothing is
        // playing, which is not a fault.
        guard callbacksFlowing else {
            referenceTime = now
            return .none
        }

        let silentFor = now - max(lastSignalTime, referenceTime)
        guard silentFor >= Self.silenceBeforeRebuild else { return .none }

        if rebuildsThisSilence < Self.maxRebuildsPerSilence {
            return .rebuild
        }
        // Audio heard earlier in this session proves permission was granted,
        // so persistent zeros after that are just silence.
        return hasHeardSignal ? .none : .showPermissionHint
    }
}

// MARK: - Capture source

@MainActor
@Observable
final class SystemAudioTapCaptureSource: AudioCaptureSource {
    let sourceID: AudioSourceID = .systemOutput

    private let policy: SystemOutputCapturePolicy
    @ObservationIgnored nonisolated private let core = AudioAnalysisCore()
    @ObservationIgnored private let session = SystemAudioTapSession()
    @ObservationIgnored private var envelope = AudioEnvelopeFollower()

    private(set) var isActive = false
    private(set) var errorMessage: String?
    private(set) var statusNote: String?
    /// True while capture is running but no sound has arrived yet in this
    /// run. macOS does not report whether System Audio Recording was allowed,
    /// so "running" alone must not be presented as "working".
    private(set) var isWaitingForSignal = false

    @ObservationIgnored private var transitionGeneration: UInt64 = 0
    @ObservationIgnored private var watchdog = SystemAudioSilenceWatchdog(startedAt: 0)
    @ObservationIgnored private var lastHealthCheck: TimeInterval = 0
    @ObservationIgnored private var isRebuilding = false
    @ObservationIgnored private var reconfigurePending = false

    init(policy: SystemOutputCapturePolicy) {
        self.policy = policy
        session.onConfigurationChanged = { [weak self] in
            Task { @MainActor [weak self] in
                await self?.rebuildAfterConfigurationChange()
            }
        }
    }

    var descriptor: AudioSourceDescriptor {
        let availability: AudioSourceAvailability
        if let reason = policy.blockReason {
            availability = .policyBlocked(reason)
        } else if policy != .wholeSystem {
            availability = .policyBlocked(AudioCapabilityRegistry.perApplicationCaptureUnavailableReason)
        } else if isActive {
            availability = .active
        } else if let errorMessage {
            availability = .failed(errorMessage)
        } else {
            availability = .available
        }

        return AudioSourceDescriptor(
            id: sourceID,
            kind: .capture,
            displayName: String(localized: "System Audio"),
            systemImage: isActive ? "speaker.wave.2.fill" : "speaker.wave.2",
            capabilities: [.pcmFrames, .captureLifecycle, .systemOutput],
            availability: availability,
            provenance: .pcm
        )
    }

    func refreshAvailability() async {
        // macOS offers no way to read System Audio Recording permission; it is
        // requested by starting the source.
    }

    func startCapture() async -> Bool {
        guard policy == .wholeSystem else { return false }
        guard !isActive else { return true }
        transitionGeneration &+= 1
        let generation = transitionGeneration
        errorMessage = nil
        statusNote = nil

        let result = await session.start(core: core)
        guard generation == transitionGeneration else {
            // Stop (or a newer start) won the race; do not leave a tap behind.
            if case .success = result { await session.stop() }
            return false
        }
        switch result {
        case .success:
            let now = ProcessInfo.processInfo.systemUptime
            watchdog = SystemAudioSilenceWatchdog(startedAt: now)
            lastHealthCheck = now
            reconfigurePending = false
            isWaitingForSignal = true
            isActive = true
            return true
        case .failure(let error):
            errorMessage = error.userMessage
            return false
        }
    }

    func stopCapture() async {
        transitionGeneration &+= 1
        let generation = transitionGeneration
        isActive = false
        isWaitingForSignal = false
        statusNote = nil
        // The session deactivates the analysis core on its own queue.
        await session.stop()
        // A start that began while the stop was in flight owns the state now.
        guard generation == transitionGeneration else { return }
        envelope.reset()
    }

    func advanceFrame(at timestamp: TimeInterval) {
        envelope.tick(core: core, isCapturing: isActive, at: timestamp)
        guard isActive, !isRebuilding, timestamp - lastHealthCheck >= 1 else { return }
        lastHealthCheck = timestamp

        switch watchdog.evaluate(callbackCount: session.deliveredCallbackCount,
                                 signalTime: session.latestSignalTime,
                                 now: timestamp) {
        case .none:
            break
        case .clearHint:
            if statusNote != nil { statusNote = nil }
            if isWaitingForSignal { isWaitingForSignal = false }
        case .showPermissionHint:
            let hint = String(localized: "No sound is reaching Threshold. If something is playing, allow Threshold under System Settings → Privacy & Security → Screen & System Audio Recording → System Audio Recording Only.")
            if statusNote != hint { statusNote = hint }
        case .rebuild:
            rebuildForSilence()
        }
    }

    func featureContribution(at _: TimeInterval) -> AudioSourceContribution? {
        let sampleTime = core.latestSampleTime
        guard isActive, sampleTime > 0 else { return nil }
        return AudioSourceContribution(
            sourceID: sourceID,
            features: AudioFeatures(
                bass: envelope.bassLevel,
                mid: envelope.midLevel,
                treble: envelope.trebleLevel,
                onset: envelope.onsetLevel,
                overall: envelope.level
            ),
            provenance: .pcm,
            timestamp: sampleTime
        )
    }

    func openSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: Recovery

    private func rebuildForSilence() {
        isRebuilding = true
        let generation = transitionGeneration
        Task { @MainActor in
            let outcome = await session.rebuild(onlyIfOtherAudioIsPlaying: true)
            isRebuilding = false
            guard generation == transitionGeneration, isActive else { return }
            let now = ProcessInfo.processInfo.systemUptime
            switch outcome {
            case .rebuilt: watchdog.didRebuild(at: now)
            case .skipped: watchdog.didSkipRebuild(at: now)
            case .failed: await failActiveCapture()
            }
            await runPendingReconfigure()
        }
    }

    private func rebuildAfterConfigurationChange() async {
        guard isActive else { return }
        guard !isRebuilding else {
            // Do not lose a device change that lands mid-rebuild.
            reconfigurePending = true
            return
        }
        isRebuilding = true
        let generation = transitionGeneration
        let outcome = await session.rebuild(onlyIfOtherAudioIsPlaying: false)
        isRebuilding = false
        guard generation == transitionGeneration, isActive else { return }
        if outcome == .failed {
            await failActiveCapture()
            return
        }
        await runPendingReconfigure()
    }

    private func runPendingReconfigure() async {
        guard reconfigurePending else { return }
        reconfigurePending = false
        await rebuildAfterConfigurationChange()
    }

    private func failActiveCapture() async {
        await stopCapture()
        errorMessage = SystemAudioTapError.startFailed(kAudioHardwareUnspecifiedError).userMessage
    }
}

#endif
