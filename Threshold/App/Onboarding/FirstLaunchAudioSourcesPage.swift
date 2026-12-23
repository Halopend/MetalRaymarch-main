import SwiftUI
import AVFoundation
#if canImport(UIKit)
import UIKit
#endif
#if os(macOS)
import AppKit
#endif

/// First-launch "Audio sources" page: one large icon per source Threshold can
/// react to on this device. The icon itself is the control. Tapping it asks
/// for that source's permission right away, so every system prompt appears
/// next to the thing the user just reached for, and the icon lights up once
/// the source is on.
struct FirstLaunchAudioSourcesPage: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    @Binding var microphoneStartsAtLaunch: Bool

    @State private var microphoneStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    @State private var isRequestingMicrophone = false
    #if os(macOS)
    @AppStorage(AudioInputLaunchPreference.systemAudioStartsAtLaunchDefaultsKey)
    private var systemAudioStartsAtLaunch = false
    #endif

    var body: some View {
        OnboardingPageShell(
            icon: "waveform",
            title: "Audio sources",
            subtitle: "Tap a source to turn it on. Every source is optional, and you can change these later in the Music controls.",
            accent: .cyan
        ) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(sources) { source in
                        OnboardingAudioSourceTile(source: source)
                            .frame(maxWidth: .infinity)
                    }
                }
                .frame(maxWidth: .infinity)

                sourceNotes
                launchOptions
            }
        } detail: {
            Label("Threshold only measures sound levels to move the visuals. Audio is never recorded, saved, or sent anywhere.",
                  systemImage: "lock.shield")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear(perform: refreshStatuses)
        .onChange(of: scenePhase) { _, phase in
            // Coming back from Settings: pick up whatever the user changed.
            if phase == .active { refreshStatuses() }
        }
        #if os(macOS)
        // The page lives in a sheet on the Mac, where scenePhase does not
        // reliably report a round trip to System Settings.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshStatuses()
        }
        #endif
    }

    private var sources: [OnboardingAudioSource] {
        var list = [microphoneSource]
        #if os(macOS)
        if let systemAudioSource { list.append(systemAudioSource) }
        #else
        list.append(appleMusicSource)
        #endif
        return list
    }

    private func refreshStatuses() {
        microphoneStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        #if !os(macOS)
        appModel.appleMusicManager.refreshAuthorizationStatus()
        #endif
    }

    // MARK: - Notes and launch options

    /// Explanations and warnings for the sources that have one right now.
    @ViewBuilder
    private var sourceNotes: some View {
        let noted = sources.filter { $0.state.message != nil }
        if !noted.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(noted) { source in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: source.state.isWarning ? "exclamationmark.triangle.fill" : source.icon)
                            .font(.caption)
                            .foregroundStyle(source.state.isWarning ? Color.orange : source.tint)
                            .frame(width: 16)
                            .accessibilityHidden(true)
                        Text(source.state.message ?? "")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    /// "Start at launch" switches, shown only for sources that are on.
    @ViewBuilder
    private var launchOptions: some View {
        let showsMicrophone = microphoneStatus == .authorized
        #if os(macOS)
        let showsSystemAudio = appModel.audioHub.sourceDescriptors.contains { $0.id == .systemOutput && $0.isActive }
        #else
        let showsSystemAudio = false
        #endif
        if showsMicrophone || showsSystemAudio {
            VStack(alignment: .leading, spacing: 8) {
                if showsMicrophone {
                    Toggle("Start microphone at launch", isOn: $microphoneStartsAtLaunch)
                        .tint(.cyan)
                        .help("Automatically start microphone input when Threshold opens.")
                }
                #if os(macOS)
                if showsSystemAudio {
                    Toggle("Start system audio at launch", isOn: $systemAudioStartsAtLaunch)
                        .tint(.indigo)
                        .help("Automatically start listening to system audio when Threshold opens.")
                }
                #endif
            }
            .font(.subheadline)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.06)))
        }
    }

    // MARK: - Microphone

    private var microphoneSource: OnboardingAudioSource {
        OnboardingAudioSource(
            id: "microphone",
            icon: "mic.fill",
            tint: .cyan,
            title: String(localized: "Microphone"),
            detail: String(localized: "Music in the room, an instrument, or an audio interface."),
            state: microphoneState,
            activate: requestMicrophone,
            deactivate: nil,
            openSettings: openMicrophoneSettings
        )
    }

    private var microphoneState: OnboardingAudioSourceState {
        if isRequestingMicrophone { return .working }
        switch microphoneStatus {
        case .authorized:
            return .on(String(localized: "Allowed"))
        case .denied:
            return .blocked(String(localized: "Microphone access is turned off for Threshold. Tap the icon to open Settings."),
                            canOpenSettings: true)
        case .restricted:
            return .blocked(String(localized: "Microphone access is restricted on this device."), canOpenSettings: false)
        case .notDetermined:
            return .idle(String(localized: "Tap to allow"))
        @unknown default:
            return .idle(String(localized: "Tap to allow"))
        }
    }

    private func requestMicrophone() {
        guard !isRequestingMicrophone else { return }
        isRequestingMicrophone = true
        Task { @MainActor in
            _ = await AVCaptureDevice.requestAccess(for: .audio)
            microphoneStatus = AVCaptureDevice.authorizationStatus(for: .audio)
            isRequestingMicrophone = false
        }
    }

    private func openMicrophoneSettings() {
        #if os(macOS)
        appModel.audioHub.openSettings(for: .microphone)
        #else
        openAppSettings()
        #endif
    }

    #if !os(macOS)
    private func openAppSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            openURL(url)
        }
    }
    #endif

    // MARK: - System audio (macOS)

    #if os(macOS)
    private var systemAudioSource: OnboardingAudioSource? {
        let hub = appModel.audioHub
        guard let descriptor = hub.sourceDescriptors.first(where: { $0.id == .systemOutput }),
              !descriptor.availability.isPolicyBlocked else { return nil }
        return OnboardingAudioSource(
            id: "systemAudio",
            icon: "speaker.wave.2.fill",
            tint: .indigo,
            title: String(localized: "System Audio"),
            detail: String(localized: "Whatever is playing on this Mac, in any app or browser."),
            state: systemAudioState(descriptor, hub: hub),
            activate: {
                Task { @MainActor in
                    _ = await hub.start(.systemOutput)
                }
            },
            deactivate: {
                systemAudioStartsAtLaunch = false
                Task { @MainActor in
                    await hub.stop(.systemOutput)
                }
            },
            openSettings: { hub.openSettings(for: .systemOutput) }
        )
    }

    private func systemAudioState(_ source: AudioSourceDescriptor, hub: AudioHub) -> OnboardingAudioSourceState {
        if hub.isStarting(.systemOutput) { return .working }
        if source.isActive {
            // Running is not the same as working: macOS does not say whether
            // the permission prompt was allowed, so wait for real sound before
            // claiming to listen.
            if let note = hub.statusNote(for: .systemOutput) {
                return .on(String(localized: "On"), message: note, isWarning: true)
            }
            if hub.isWaitingForSignal(.systemOutput) {
                return .on(String(localized: "On"),
                           message: String(localized: "Waiting for sound. Play something on this Mac to check it is working."))
            }
            return .on(String(localized: "Listening"))
        }
        if case .failed(let message) = source.availability {
            return .idle(String(localized: "Tap to try again"), message: message)
        }
        return .idle(String(localized: "Tap to turn on"),
                     message: String(localized: "macOS asks for System Audio Recording permission when you turn System Audio on."))
    }
    #endif

    // MARK: - Apple Music (iPhone, iPad, Vision Pro)

    #if !os(macOS)
    private var appleMusicSource: OnboardingAudioSource {
        let manager = appModel.appleMusicManager
        return OnboardingAudioSource(
            id: "appleMusic",
            icon: "music.note",
            tint: .pink,
            title: "Apple Music",
            detail: String(localized: "Songs and playlists from your library."),
            state: appleMusicState(manager),
            activate: { manager.requestAuthorization() },
            deactivate: nil,
            openSettings: openAppSettings
        )
    }

    private func appleMusicState(_ manager: AppleMusicManager) -> OnboardingAudioSourceState {
        switch AppleMusicServiceAdapter(manager: manager).connectionStatus {
        case .connected:
            return .on(String(localized: "Connected"))
        case .connecting:
            return .working
        case .disconnected:
            return .idle(String(localized: "Tap to connect"))
        case .error(let message):
            switch manager.authorizationStatus {
            case .denied:
                return .blocked(message, canOpenSettings: true)
            case .restricted:
                return .blocked(message, canOpenSettings: false)
            default:
                return .idle(String(localized: "Tap to connect"), message: message)
            }
        }
    }
    #endif
}

// MARK: - Model

enum OnboardingAudioSourceState: Equatable {
    /// Not turned on yet. The label says what tapping the icon does.
    case idle(String, message: String? = nil)
    /// A system prompt or connection is in flight.
    case working
    /// Access granted / source running, with an optional note.
    case on(String, message: String? = nil, isWarning: Bool = false)
    /// Access was refused or is not possible here.
    case blocked(String, canOpenSettings: Bool)

    var isOn: Bool {
        if case .on = self { return true }
        return false
    }

    var isWarning: Bool {
        switch self {
        case .blocked: return true
        case .on(_, _, let isWarning): return isWarning
        case .idle, .working: return false
        }
    }

    var message: String? {
        switch self {
        case .idle(_, let message): return message
        case .on(_, let message, _): return message
        case .blocked(let message, _): return message
        case .working: return nil
        }
    }

    /// The short line under the source's name.
    var statusLabel: String {
        switch self {
        case .idle(let label, _): return label
        case .working: return String(localized: "Asking…")
        case .on(let label, _, _): return label
        case .blocked(_, let canOpenSettings):
            return canOpenSettings ? String(localized: "Tap for Settings") : String(localized: "Unavailable")
        }
    }
}

struct OnboardingAudioSource: Identifiable {
    let id: String
    let icon: String
    let tint: Color
    let title: String
    let detail: String
    let state: OnboardingAudioSourceState
    /// Turns the source on (and triggers its permission prompt).
    let activate: () -> Void
    /// Turns the source off again. Nil when "on" just means access is granted.
    let deactivate: (() -> Void)?
    let openSettings: () -> Void

    /// What tapping the icon does in the current state, if anything.
    var tapAction: (() -> Void)? {
        switch state {
        case .idle: return activate
        case .working: return nil
        case .on: return deactivate
        case .blocked(_, let canOpenSettings): return canOpenSettings ? openSettings : nil
        }
    }
}

// MARK: - Tile

/// The big tappable icon for one source, with its name and status underneath.
/// Shared with the Mac's Input › Sources page so both look and act the same.
struct OnboardingAudioSourceTile: View {
    let source: OnboardingAudioSource

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bounce = 0

    private static let diameter: CGFloat = 92

    var body: some View {
        Button {
            guard let action = source.tapAction else { return }
            bounce += 1
            action()
        } label: {
            VStack(spacing: 10) {
                icon
                VStack(spacing: 3) {
                    Text(source.title)
                        .font(.headline)
                    Text(source.state.statusLabel)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(statusStyle)
                        .contentTransition(.opacity)
                    Text(source.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(OnboardingAudioSourceTileButtonStyle(reduceMotion: reduceMotion))
        .animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.7), value: source.state)
        // Label the Button itself (do not replace it with a plain element), so
        // it keeps its button role and press action for VoiceOver.
        .accessibilityLabel(Text("\(source.title), \(source.state.statusLabel)"))
        .accessibilityHint(Text(source.detail))
        .accessibilityAddTraits(source.state.isOn ? .isSelected : [])
    }

    private var icon: some View {
        ZStack {
            Circle()
                .fill(
                    source.state.isOn
                        ? AnyShapeStyle(LinearGradient(colors: [source.tint, source.tint.opacity(0.7)],
                                                       startPoint: .top, endPoint: .bottom))
                        : AnyShapeStyle(source.tint.opacity(0.14))
                )
            Circle()
                .strokeBorder(source.tint.opacity(source.state.isOn ? 0 : 0.45), lineWidth: 1.5)

            if source.state == .working {
                ProgressView()
                    .controlSize(.regular)
            } else {
                Image(systemName: source.icon)
                    .font(.system(size: 36, weight: .semibold))
                    .foregroundStyle(source.state.isOn ? Color.white : source.tint)
                    .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? 0 : bounce)
                    .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? false : source.state.isOn)
            }
        }
        .frame(width: Self.diameter, height: Self.diameter)
        .shadow(color: source.state.isOn ? source.tint.opacity(0.55) : .clear, radius: 14, y: 4)
        .overlay(alignment: .bottomTrailing) { badge }
        .opacity(isUnavailable ? 0.5 : 1)
    }

    @ViewBuilder
    private var badge: some View {
        if source.state.isWarning {
            badgeImage("exclamationmark.circle.fill", color: .orange)
        } else if source.state.isOn {
            badgeImage("checkmark.circle.fill", color: .green)
        }
    }

    private func badgeImage(_ name: String, color: Color) -> some View {
        Image(systemName: name)
            .font(.system(size: 24, weight: .bold))
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, color)
            .transition(.scale.combined(with: .opacity))
    }

    private var isUnavailable: Bool {
        if case .blocked(_, false) = source.state { return true }
        return false
    }

    private var statusStyle: AnyShapeStyle {
        if source.state.isWarning { return AnyShapeStyle(.orange) }
        if source.state.isOn { return AnyShapeStyle(.green) }
        return AnyShapeStyle(source.tint)
    }
}

/// Presses in like a physical button, so the icon reads as the control.
private struct OnboardingAudioSourceTileButtonStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.92 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}
