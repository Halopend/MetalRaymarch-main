//
//  AudioCaptureSource.swift
//  Threshold
//
//  Platform adapters that translate a capture backend into normalized feature
//  contributions. `AudioHub` owns these adapters; views and renderers never
//  need to know the platform-specific capture implementation.
//

import AVFoundation
import Foundation

#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

@MainActor
protocol AudioCaptureSource: AnyObject {
    var sourceID: AudioSourceID { get }
    var descriptor: AudioSourceDescriptor { get }
    var isActive: Bool { get }
    /// A hint shown under the source while it is running but something looks
    /// wrong (for example, capture is live and nothing is arriving).
    var statusNote: String? { get }
    /// True while the source is running but has not received any sound yet.
    var isWaitingForSignal: Bool { get }

    func refreshAvailability() async
    func startCapture() async -> Bool
    func stopCapture() async
    /// Advance display-cadence smoothing toward the analysis core's latest
    /// targets. Called once per `AudioHub.updateFrame()` tick.
    func advanceFrame(at timestamp: TimeInterval)
    func featureContribution(at timestamp: TimeInterval) -> AudioSourceContribution?
}

extension AudioCaptureSource {
    var statusNote: String? { nil }
    var isWaitingForSignal: Bool { false }
}

@MainActor
final class MicrophoneCaptureSource: AudioCaptureSource {
    let sourceID: AudioSourceID = .microphone
    private let analyzer: AudioAnalyzer

    init(analyzer: AudioAnalyzer) {
        self.analyzer = analyzer
    }

    var isActive: Bool { analyzer.isMicrophoneCapturing }

    var descriptor: AudioSourceDescriptor {
        let availability: AudioSourceAvailability
#if targetEnvironment(simulator)
        availability = .unavailable(String(localized: "Microphone capture is unavailable in iPad Simulator. Run Threshold on a physical iPad to use audio input."))
#else
        if analyzer.isMicrophoneCapturing {
            availability = .active
        } else {
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .denied, .restricted:
                availability = .unavailable(microphoneSettingsMessage)
            case .notDetermined:
                availability = .permissionRequired(String(localized: "Microphone permission is requested only when you start this source."))
            case .authorized:
                if let errorMessage = analyzer.errorMessage {
                    availability = .failed(errorMessage)
                } else {
                    availability = .available
                }
            @unknown default:
                availability = .failed(String(localized: "Microphone permission status could not be determined."))
            }
        }
#endif

        return AudioSourceDescriptor(
            id: sourceID,
            kind: .capture,
            displayName: String(localized: "Microphone"),
            systemImage: analyzer.isMicrophoneCapturing ? "mic.fill" : "mic",
            capabilities: [.pcmFrames, .captureLifecycle],
            availability: availability,
            provenance: .pcm
        )
    }

    func refreshAvailability() async {
        // AVFoundation requests microphone access only from startCapture().
    }

    func startCapture() async -> Bool {
#if targetEnvironment(simulator)
        return false
#else
        await analyzer.startCaptureIfNeeded()
#endif
    }

    func stopCapture() async {
        await analyzer.stopCapture()
    }

    func advanceFrame(at timestamp: TimeInterval) {
        analyzer.tickEnvelopes(at: timestamp)
    }

    func openSettings() {
        #if os(macOS)
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") else { return }
        NSWorkspace.shared.open(url)
        #elseif canImport(UIKit)
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
        #endif
    }

    func featureContribution(at _: TimeInterval) -> AudioSourceContribution? {
        let sampleTime = analyzer.lastSampleTime
        guard analyzer.isMicrophoneCapturing, sampleTime > 0 else { return nil }
        return AudioSourceContribution(
            sourceID: sourceID,
            features: AudioFeatures(
                bass: analyzer.bassLevel,
                mid: analyzer.midLevel,
                treble: analyzer.trebleLevel,
                onset: analyzer.onsetLevel,
                overall: analyzer.level
            ),
            provenance: .pcm,
            timestamp: sampleTime
        )
    }

    private var microphoneSettingsMessage: String {
        #if os(macOS)
        return String(localized: "Microphone access is denied. Enable Threshold in System Settings → Privacy & Security → Microphone.")
        #else
        return String(localized: "Microphone access is denied. Enable it in Settings.")
        #endif
    }
}

/// Apple Music's current implementation publishes timing/BPM-derived levels,
/// not decoded PCM. It is intentionally a separate feature origin so the UI,
/// mixer, and persisted state can distinguish it from a real captured signal.
@MainActor
final class AppleMusicMetadataFeatureSource {
    private let manager: AppleMusicManager
    /// Rate limit for the render-loop-driven path: `advanceFrame()` used to run
    /// inside EVERY AudioHub frame (~60 Hz on the main actor), each one doing
    /// MediaPlayer IPC reads (`playbackState` / `nowPlayingItem` /
    /// `currentPlaybackTime`) — even while the microphone was the active
    /// source (M41). The manager's own monitor task polls at 200 ms; the
    /// render-loop path now matches that cadence.
    private var lastAdvanceAt: TimeInterval = 0
    private static let advancePollInterval: TimeInterval = 0.2

    init(manager: AppleMusicManager) {
        self.manager = manager
    }

    var descriptor: AudioSourceDescriptor {
        #if os(macOS)
        return AudioSourceDescriptor(
            id: .appleMusic,
            kind: .mediaContext,
            displayName: "Apple Music",
            systemImage: "apple.logo",
            capabilities: [.nowPlaying, .transport, .library, .metadataTempo],
            availability: .unavailable(String(localized: "Apple Music playback and library access are not included in this macOS build.")),
            provenance: .metadataSynthetic
        )
        #else
        return AudioSourceDescriptor(
            id: .appleMusic,
            kind: .mediaContext,
            displayName: "Apple Music",
            systemImage: "apple.logo",
            capabilities: [.nowPlaying, .transport, .library, .metadataTempo],
            availability: manager.isActive ? .active : .available,
            provenance: .metadataSynthetic
        )
        #endif
    }

    /// Manager-backed liveness for the AudioHub fallback timer (M40): the
    /// Apple Music source family is metadata, not a capture source, so its
    /// keep-alive signal rides the manager's own active flag.
    var isActive: Bool { manager.isActive }

    func advanceFrame() {
        manager.ensurePlaybackMonitoringIfAuthorized()
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastAdvanceAt >= Self.advancePollInterval else { return }
        lastAdvanceAt = now
        manager.updateFrame()
    }

    func featureContribution(at timestamp: TimeInterval) -> AudioSourceContribution? {
        guard manager.isActive else { return nil }
        return AudioSourceContribution(
            sourceID: .appleMusic,
            features: AudioFeatures(
                bass: manager.bassLevel,
                mid: manager.midLevel,
                treble: manager.trebleLevel,
                onset: manager.beatIntensity,
                overall: manager.overallLevel
            ),
            provenance: .metadataSynthetic,
            timestamp: timestamp
        )
    }
}
