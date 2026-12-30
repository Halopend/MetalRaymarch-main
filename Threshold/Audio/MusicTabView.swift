//
//  MusicTabView.swift
//  Threshold
//
//  Unified music sidebar tab.
//  Shows a single "Now Playing" card, service toggle, unified library
//  browser (works for any registered MusicServiceProvider), playback
//  controls, and fractal audio-reactivity settings.
//

import SwiftUI
#if os(iOS)
import UIKit
#endif

// MARK: - Music Tab Content

struct MusicTabContent: View {
    @Environment(AppModel.self) private var appModel
    /// One live transformation plus every descriptor-derived field that can be
    /// assigned to audio. The model remains slot-based for scene compatibility;
    /// `MusicReactiveMappingKey` distinguishes the individual fields.
    private struct TransformAudioAssignment: Identifiable {
        let slot: Int
        let opID: UUID
        let kind: SpaceWarpKind
        let fields: [SpaceWarpMusicFieldDescriptor]

        var id: UUID { opID }
        var target: MusicReactiveTarget { MusicReactiveTarget.allSpaceWarpCases[slot] }

        func mappingKey(for field: SpaceWarpField) -> MusicReactiveMappingKey {
            MusicReactiveMappingKey(target: target, spaceWarpField: field)
        }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.usesPhoneLayout) private var usesPhoneLayout
    @Environment(\.openWindow) private var openWindow
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.menuAdjustmentActions) private var menuAdjustmentActions
    @Bindable var cache: ControlStateStore

    private let musicService: MusicService
    private let audioHub: AudioHub
    private let renderSettings: RenderSettings

    @State private var viewModel: MusicTabViewModel
    var tabSelection: Binding<MusicRailSection>? = nil
    @State private var localTabSelection: MusicRailSection = .playback
    @AppStorage(TransformationExperienceMode.defaultsKey)
    private var transformationExperienceModeRaw = TransformationExperienceMode.justUse.rawValue
    @AppStorage(TransformationUnlockProgress.defaultsKey)
    private var mappedLessonIDsRaw = ""
    @AppStorage(AudioInputLaunchPreference.microphoneStartsAtLaunchDefaultsKey)
    private var microphoneStartsAtLaunch = false
    @AppStorage(AudioInputLaunchPreference.systemAudioStartsAtLaunchDefaultsKey)
    private var systemAudioStartsAtLaunch = false
    @State private var isShowingVisualizationAddPopover = false
    @State private var isHoldingVisualizationAddAdjustment = false
    /// The mapping currently being pressed for a temporary isolation preview.
    /// Keeping the identity locally prevents a cancelled or overlapping gesture
    /// from clearing another mapping's session.
    @State private var heldIsolationMappingID: UUID?
    /// One-shot request for the mapping list to scroll to a card (Audio Targets jump).
    @State private var scrollToMappingID: UUID?
    /// Card briefly highlighted after a jump so the eye lands on it.
    @State private var highlightedMappingID: UUID?
    /// Natural height of the Audio Targets content, so the pinned copy can hug
    /// short lists and only scroll once it reaches its cap.
    @State private var audioTargetsContentHeight: CGFloat = 0

    private var transformationExperienceMode: TransformationExperienceMode {
        TransformationExperienceMode.decode(transformationExperienceModeRaw)
    }

    private var mappedTransformationIDs: Set<Int32> {
        TransformationUnlockProgress.runtimeKindIDs(
            from: TransformationUnlockProgress.decode(mappedLessonIDsRaw)
        )
    }

    private var effectiveTabSelection: Binding<MusicRailSection> {
        Binding(
            get: { normalizedMusicSection(tabSelection?.wrappedValue ?? localTabSelection) },
            set: { newValue in
                let normalized = normalizedMusicSection(newValue)
                localTabSelection = normalized
                tabSelection?.wrappedValue = normalized
            }
        )
    }

    private func normalizedMusicSection(_ tab: MusicRailSection) -> MusicRailSection {
        let canonical = tab.canonical
        #if os(macOS)
        switch canonical {
        case .songs, .playlists, .albums:
            return .playback
        case .parameters, .playback, .reactive, .mappings, .presets:
            return canonical
        }
        #else
        return canonical
        #endif
    }

    private var activeMusicPermutationCount: Int {
        guard cache.audioReactive.fractalAudioReactiveEnabled else { return 0 }
        if cache.isolatedMusicReactiveMappingID != nil { return 1 }
        return cache.audioReactive.musicReactiveMappings.filter(\.isEnabled).count
    }

    private var hasFlashingVisualMappings: Bool {
        cache.audioReactive.musicReactiveMappings.contains(where: \.hasFlashingRisk)
    }

    private var canAddVisualizationMapping: Bool {
        cache.audioReactive.fractalAudioReactiveEnabled && !availableMappingTargetsToAdd.isEmpty
    }

    /// Phone-sized window (set by the iOS root from the window size).
    private var isIPhone: Bool {
        usesPhoneLayout
    }

    init(
        cache: ControlStateStore,
        musicService: MusicService,
        audioHub: AudioHub,
        renderSettings: RenderSettings,
        tabSelection: Binding<MusicRailSection>? = nil
    ) {
        self.cache = cache
        self.musicService = musicService
        self.audioHub = audioHub
        self.renderSettings = renderSettings
        self.tabSelection = tabSelection
        _viewModel = State(initialValue: MusicTabViewModel(musicService: musicService))
    }

    var body: some View {
        VStack(spacing: 10) {
            Group {
                switch effectiveTabSelection.wrappedValue {
                case .parameters:
                    // ContentView owns the full parameter page so it can share
                    // the same scene-control surface with gesture and radial
                    // navigation. This branch keeps the binding exhaustive for
                    // callers that use MusicTabContent directly.
                    EmptyView()
                case .playback:
                    #if os(macOS)
                    macAudioVisualizerDashboard
                    #else
                    ScrollView(.vertical, showsIndicators: true) {
                        VStack(spacing: 10) {
                            serviceToggle

                            nowPlayingCard

                            if let commandErrorMessage = viewModel.commandErrorMessage {
                                Text(commandErrorMessage)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }

                            connectionsSection

                            if viewModel.hasMultipleConnectedProviders {
                                servicePrioritySection
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                    }
                    #endif

                case .songs:
                    librarySongsSection

                case .playlists:
                    libraryPlaylistsSection

                case .albums:
                    libraryAlbumsSection

                case .reactive, .mappings, .presets:
                    inputReactivePage
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .onChange(of: isShowingVisualizationAddPopover) { _, isPresented in
            updateVisualizationAddPopoverAdjustment(isPresented: isPresented)
            // Expand/collapse state now lives inside VisualizationAddPopover, so it
            // resets to compact automatically each time the popover is re-presented.
        }
        #if os(macOS)
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase != .active {
                Task { @MainActor in
                    await audioHub.stopTransientSources()
                }
            }
        }
        #endif
        .onDisappear {
            updateVisualizationAddPopoverAdjustment(isPresented: false)
            endIsolationPreview()
        }
    }

    private var hasEnabledMappings: Bool {
        cache.audioReactive.musicReactiveMappings.contains(where: \.isEnabled)
    }

    /// Audio is arriving, but nothing turns it into motion: React is off (a
    /// scene loaded with it off, or the microphone started at launch), or no
    /// mapping is enabled.
    @ViewBuilder
    private var idleInputNotice: some View {
        let isLive = audioHub.sourceDescriptors.contains { $0.kind == .capture && $0.isActive }
        let reacts = cache.audioReactive.fractalAudioReactiveEnabled
        if isLive, !reacts || !hasEnabledMappings {
            HStack(spacing: 10) {
                Image(systemName: "waveform.badge.exclamationmark")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text(reacts ? "Audio is coming in, but no control is mapped to it."
                            : "Audio is coming in, but React is off for this scene.")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button(reacts ? "Add Default Mix" : "Turn On") {
                    if reacts { applyPreset(.electronic) } else { reactToMusicBinding.wrappedValue = true }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.12)))
        }
    }

    private var inputReactivePage: some View {
        VStack(spacing: 10) {
            idleInputNotice
            if !isIPhone {
                visualizationHeaderSection
                // Pinned on larger layouts so every mapping stays one tap away
                // while the card list scrolls underneath.
                if showsAudioTargets {
                    pinnedAudioTargetsSection
                }
            }

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(spacing: 10) {
                        // Share the mappings' scroll on phone: the audio controls
                        // and Quick Mix move away as the user focuses on a mapping.
                        if isIPhone {
                            visualizationHeaderSection
                        }
                        if isIPhone && showsAudioTargets {
                            audioTargetsSection
                        }
                        reactivitySection
                        presetsSection
                        #if !os(macOS)
                        // Source owns the live signal monitor on Mac. Other
                        // platforms do not expose that capture dashboard, so keep
                        // the meters here for them.
                        levelMeters
                        #endif
                    }
                    .padding(.bottom, 10)
                }
                .onChange(of: scrollToMappingID) { _, id in
                    guard let id else { return }
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) {
                        proxy.scrollTo(id, anchor: .top)
                    }
                    scrollToMappingID = nil
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func updateVisualizationAddPopoverAdjustment(isPresented: Bool) {
#if os(macOS)
        if isPresented {
            guard !isHoldingVisualizationAddAdjustment else { return }
            isHoldingVisualizationAddAdjustment = true
            menuAdjustmentActions.begin()
        } else {
            guard isHoldingVisualizationAddAdjustment else { return }
            isHoldingVisualizationAddAdjustment = false
            menuAdjustmentActions.end()
        }
#endif
    }

    #if os(macOS)
    private var macAudioVisualizerDashboard: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(spacing: 10) {
                macAudioInputHero
                levelMeters
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }

    private var macAudioInputHero: some View {
        let isLive = audioHub.sourceDescriptors.contains { $0.kind == .capture && $0.isActive }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Audio Input Visualizer")
                        .font(.headline)
                    Text("Use the Mac microphone, or system audio to react to whatever is playing on this Mac.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)

                // Freshness-aware status: a capture source can claim to be live
                // while its route has stalled (device unplugged, stream dead).
                // The snapshot goes inactive within 0.35 s of samples stopping,
                // so "Live but inactive snapshot" means no signal is arriving.
                TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                    let hasFreshSignal = audioHub.latestSnapshot().isActive
                    Label(isLive ? (hasFreshSignal ? "Live" : "No Signal") : "Ready",
                          systemImage: isLive ? AppIcons.waveformCircleFill : AppIcons.circleDashed)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(isLive ? (hasFreshSignal ? AnyShapeStyle(.green) : AnyShapeStyle(.orange)) : AnyShapeStyle(.secondary))
                }
            }

            // Every capture source the hub offers (microphone, system audio),
            // as the same large tappable icons the first-launch window uses.
            // Only listing the microphone here left system audio unreachable.
            let tiles = macAudioSourceTiles
            HStack(alignment: .top, spacing: 12) {
                ForEach(tiles) { tile in
                    OnboardingAudioSourceTile(source: tile)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(maxWidth: .infinity)
            .task { await audioHub.refreshAvailability() }

            ForEach(tiles.filter { $0.state.message != nil }) { tile in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: tile.state.isWarning ? "exclamationmark.triangle.fill" : tile.icon)
                        .font(.caption)
                        .foregroundStyle(tile.state.isWarning ? Color.orange : tile.tint)
                        .frame(width: 16)
                        .accessibilityHidden(true)
                    Text(tile.state.message ?? "")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Toggle("Start microphone at launch", isOn: $microphoneStartsAtLaunch)
                .font(.caption)
                .help("Automatically start microphone input when Threshold opens.")
            if descriptor(for: .systemOutput)?.isActive == true || systemAudioStartsAtLaunch {
                Toggle("Start system audio at launch", isOn: $systemAudioStartsAtLaunch)
                    .font(.caption)
                    .help("Automatically start listening to system audio when Threshold opens.")
            }

            Button("Reactivity") {
                effectiveTabSelection.wrappedValue = .reactive
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.blue.opacity(0.08)))
    }

    /// One tile per capture source that can be offered. Tapping starts or
    /// stops it; a source macOS has refused opens System Settings instead.
    private var macAudioSourceTiles: [OnboardingAudioSource] {
        audioHub.sourceDescriptors
            .filter { $0.kind == .capture && !$0.availability.isPolicyBlocked }
            .map { source in
                let isSystem = source.id == .systemOutput
                return OnboardingAudioSource(
                    id: source.id.rawValue,
                    icon: isSystem ? "speaker.wave.2.fill" : "mic.fill",
                    tint: isSystem ? .indigo : .cyan,
                    title: source.displayName,
                    detail: isSystem
                        ? String(localized: "Whatever is playing on this Mac, in any app or browser.")
                        : String(localized: "Music in the room, an instrument, or an audio interface."),
                    state: macAudioSourceState(source),
                    activate: { toggleAudioSource(source.id, preset: .electronic) },
                    deactivate: {
                        if isSystem { systemAudioStartsAtLaunch = false }
                        toggleAudioSource(source.id, preset: .electronic)
                    },
                    openSettings: { audioHub.openSettings(for: source.id) }
                )
            }
    }

    private func macAudioSourceState(_ source: AudioSourceDescriptor) -> OnboardingAudioSourceState {
        if audioHub.isStarting(source.id) { return .working }
        if source.isActive {
            // Running is not the same as working: wait for real sound before
            // claiming to listen.
            if let note = audioHub.statusNote(for: source.id) {
                return .on(String(localized: "On"), message: note, isWarning: true)
            }
            if audioHub.isWaitingForSignal(source.id) {
                return .on(String(localized: "On"),
                           message: String(localized: "Waiting for sound. Play something on this Mac to check it is working."))
            }
            return .on(String(localized: "Listening"))
        }
        switch source.availability {
        case .unavailable(let message), .policyBlocked(let message):
            return .blocked(message, canOpenSettings: audioHub.canOpenSettings(for: source.id))
        case .failed(let message):
            return .idle(String(localized: "Tap to try again"), message: message)
        case .permissionRequired(let message):
            return .idle(String(localized: "Tap to turn on"), message: message)
        case .available, .active:
            return .idle(String(localized: "Tap to turn on"))
        }
    }
    #endif

    private var reactToMusicBinding: Binding<Bool> {
        Binding(
            get: { cache.audioReactive.fractalAudioReactiveEnabled },
            set: { isOn in
                cache.audioReactive.fractalAudioReactiveEnabled = isOn
                cache.push(\.fractalAudioReactiveEnabled, value: isOn)
                if isOn {
                    cache.display.lightingMode = .audioReactive
                    cache.push(\.lightingMode, value: .audioReactive)
                    // React with nothing mapped looks broken: the meters move
                    // and the fractal doesn't. Start from the default mix.
                    if !hasEnabledMappings { applyPreset(.electronic) }
                }
            }
        )
    }

    private var visualizationAddButton: some View { visualizationAddButton(compact: false) }

    /// `compact` shortens the label to "Add" for the one-row iPhone header.
    private func visualizationAddButton(compact: Bool) -> some View {
        Button {
            isShowingVisualizationAddPopover.toggle()
        } label: {
            Label(compact ? "Add" : "Add Control", systemImage: AppIcons.plusCircleFill)
                .font(.caption.weight(.semibold))
                .foregroundStyle(canAddVisualizationMapping ? .blue : .secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    Capsule()
                        .fill((canAddVisualizationMapping ? Color.blue : Color.secondary).opacity(0.12))
                )
                .overlay(
                    Capsule()
                        .stroke((canAddVisualizationMapping ? Color.blue : Color.secondary).opacity(0.22), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .disabled(!canAddVisualizationMapping)
        .opacity(canAddVisualizationMapping ? 1.0 : 0.72)
        .popover(isPresented: $isShowingVisualizationAddPopover, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
            // The popover owns its expand/collapse state internally (see
            // VisualizationAddPopover). Critically, toggling a category must NOT
            // mutate state on *this* view — doing so re-renders the anchor button
            // and macOS dismisses the popover mid-interaction (the bug this fixes).
            VisualizationAddPopover(
                available: availableMappingTargetsToAdd,
                fractalType: cache.fractalType,
                onPick: { target in
                    addMapping(target)
                    isShowingVisualizationAddPopover = false
                },
                onClose: { isShowingVisualizationAddPopover = false }
            )
            .interactiveDismissDisabled()
        }
    }


    private var visualizationHeaderSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if isIPhone {
                // One row for title, live count, Add and the master switch;
                // the Quick Mix dials sit underneath, always visible.
                HStack(spacing: 8) {
                    Text("Audio Reactivity")
                        .font(.subheadline.bold())
                        .lineLimit(1)
                        .layoutPriority(1)
                    activeMappingCountBadge
                    Spacer(minLength: 0)
                    if cache.audioReactive.fractalAudioReactiveEnabled {
                        visualizationAddButton(compact: true)
                    }
                    Toggle("React to Audio", isOn: reactToMusicBinding)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }

                if cache.audioReactive.fractalAudioReactiveEnabled {
                    HStack(spacing: 0) {
                        QuickMixDial(label: "Amount", value: quickMixAmountBinding,
                                     display: quickMixPercent(cache.audioReactive.fractalAudioAmount),
                                     entry: .percent, showsFlashingWarning: hasFlashingVisualMappings)
                            .frame(maxWidth: .infinity)
                        QuickMixDial(label: "Drop", value: quickMixDropBinding,
                                     display: quickMixPercent(cache.audioReactive.fractalBeatPunch),
                                     entry: .percent)
                            .frame(maxWidth: .infinity)
                        QuickMixDial(label: "Damping", value: quickMixDampingPositionBinding,
                                     display: quickMixPercent(cache.audioReactive.fractalAudioDamping),
                                     entry: quickMixDampingEntry)
                            .frame(maxWidth: .infinity)
                    }
                    .padding(.top, 2)
                }
            } else {
                // One row for title, live count, Add Control and the master
                // switch; the Quick Mix sliders sit directly underneath with
                // no nested tiles or reserved height.
                HStack(spacing: 10) {
                    Text("Audio Reactivity")
                        .font(.subheadline.bold())
                    activeMappingCountBadge

                    Spacer(minLength: 0)

                    if cache.audioReactive.fractalAudioReactiveEnabled {
                        visualizationAddButton
                    }
                    Toggle("React to Audio", isOn: reactToMusicBinding)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }

                if cache.audioReactive.fractalAudioReactiveEnabled {
                    // Quick Mix: three scrub fields on one line. Drag sideways
                    // to change a value; double-click its readout to type one.
                    HStack(spacing: 6) {
                        QuickMixScrubField(label: "Amount", value: quickMixAmountBinding,
                                           display: quickMixPercent(cache.audioReactive.fractalAudioAmount),
                                           entry: .percent, showsFlashingWarning: hasFlashingVisualMappings)
                        QuickMixScrubField(label: "Drop", value: quickMixDropBinding,
                                           display: quickMixPercent(cache.audioReactive.fractalBeatPunch),
                                           entry: .percent)
                        QuickMixScrubField(label: "Damping", value: quickMixDampingPositionBinding,
                                           display: quickMixPercent(cache.audioReactive.fractalAudioDamping),
                                           entry: quickMixDampingEntry)
                    }
                }
            }

            if !cache.audioReactive.fractalAudioReactiveEnabled {
                Text("Enable React to Audio to add parameter mappings.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            } else if availableMappingTargetsToAdd.isEmpty {
                Text("All other available parameters are already mapped.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.blue.opacity(0.08)))
    }

    // MARK: - Saved Reactivity Presets

    private var presetsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Saved Reactivity Presets", systemImage: AppIcons.squareStack3dUp)
                    .font(.subheadline.bold())
                Spacer()
                Text("\(viewModel.musicPresets.count)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            // Save row: name field + save button
            HStack(spacing: 8) {
                TextField("Preset name", text: $viewModel.musicPresetName)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                    .onSubmit { viewModel.saveMusicPreset(using: cache) }

                Button {
                    viewModel.saveMusicPreset(using: cache)
                } label: {
                    Label("Save", systemImage: AppIcons.plusCircleFill)
                        .font(.caption)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(viewModel.musicPresetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if viewModel.musicPresets.isEmpty {
                Text("Save the current amount, drop, damping, sensitivities, and parameter mappings as a reusable preset.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                LazyVStack(spacing: 6) {
                    ForEach(viewModel.musicPresets) { preset in
                        presetRow(preset)
                    }
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.purple.opacity(0.10)))
    }

    private func presetRow(_ preset: MusicReactivePreset) -> some View {
        HStack(spacing: 8) {
            Image(systemName: AppIcons.waveform)
                .font(.caption)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 1) {
                Text(preset.name)
                    .font(.caption.bold())
                    .lineLimit(1)
                Text("\(preset.mappings.count) mappings")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button("Load") {
                viewModel.loadMusicPreset(preset, into: cache)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button(role: .destructive) {
                viewModel.deleteMusicPreset(preset.id)
            } label: {
                Image(systemName: AppIcons.trash)
                    .font(.caption2)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.25)))
    }

    /// Live mapping count next to the section title.
    private var activeMappingCountBadge: some View {
        HStack(spacing: 4) {
            Image(systemName: cache.audioReactive.fractalAudioReactiveEnabled ? AppIcons.waveformCircleFill : AppIcons.waveformCircle)
            Text("\(activeMusicPermutationCount)")
                .monospacedDigit()
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(cache.audioReactive.fractalAudioReactiveEnabled ? .blue : .secondary)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(activeMusicPermutationCount) active mappings")
    }

    // MARK: Quick Mix values

    private func quickMixPercent(_ value: Float) -> String {
        Double(value).formatted(.percent.precision(.fractionLength(0)))
    }

    private var quickMixAmountBinding: Binding<Float> {
        Binding(
            get: { cache.audioReactive.fractalAudioAmount },
            set: { v in cache.audioReactive.fractalAudioAmount = v; cache.push(\.fractalAudioAmount, value: v) })
    }

    private var quickMixDropBinding: Binding<Float> {
        Binding(
            get: { cache.audioReactive.fractalBeatPunch },
            set: { v in cache.audioReactive.fractalBeatPunch = v; cache.push(\.fractalBeatPunch, value: v) })
    }

    /// Damping is set in curved position space (see
    /// AudioReactiveConfig.damping(fromSliderPosition:)); the readout and typed
    /// values are the real damping.
    private var quickMixDampingPositionBinding: Binding<Float> {
        Binding(
            get: { AudioReactiveConfig.sliderPosition(fromDamping: cache.audioReactive.fractalAudioDamping) },
            set: { p in
                let v = AudioReactiveConfig.damping(fromSliderPosition: p)
                cache.audioReactive.fractalAudioDamping = v
                cache.push(\.fractalAudioDamping, value: v)
            })
    }

    private var quickMixDampingEntry: ParameterValueEntry {
        .custom(
            toEntry: { Double(AudioReactiveConfig.damping(fromSliderPosition: Float($0))) * 100 },
            fromEntry: { Double(AudioReactiveConfig.sliderPosition(fromDamping: Float($0 / 100))) },
            monotonic: true)
    }

    private var librarySearchBinding: Binding<String> {
        Binding(get: { viewModel.librarySearch }, set: { viewModel.librarySearch = $0 })
    }

    // MARK: - Service Toggle

    private var serviceToggle: some View {
        let music = musicService
        let connected = music.connectedProviders
        return Group {
            if connected.count > 1 {
                VStack(spacing: 6) {
                    HStack {
                        Text("Active Service")
                            .font(.subheadline.bold())
                        Spacer()
                    }
                    Picker("Service", selection: Binding(
                        get: { viewModel.activeServiceSelectionID },
                        set: { newID in viewModel.setActiveService(newID) }
                    )) {
                        ForEach(connected, id: \.serviceID) { provider in
                            Label(provider.displayName, systemImage: provider.iconName)
                                .tag(provider.serviceID)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.blue.opacity(0.08)))
            }
        }
    }

    // MARK: - Unified Now Playing

    private var nowPlayingCard: some View {
        let music = musicService
        return VStack(spacing: 10) {
            if let track = music.nowPlaying {
                // Track info
                HStack(spacing: 12) {
                    // Album art
                    if let artURL = track.artworkURL {
                        AsyncImage(url: artURL) { image in
                            image.resizable().aspectRatio(contentMode: .fill)
                        } placeholder: {
                            artPlaceholder(for: track.source)
                        }
                        .frame(width: 56, height: 56)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    } else {
                        artPlaceholder(for: track.source)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.title)
                            .font(.headline)
                            .lineLimit(1)
                        Text(track.artist)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()

                    Image(systemName: music.sourceIcon)
                        .font(.caption)
                        .foregroundStyle(music.accentColor)
                }

                // Progress bar
                TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                    VStack(spacing: 4) {
                        ProgressView(value: Double(music.progressFraction))
                            .tint(music.accentColor)
                        HStack {
                            Text(music.currentTimeString)
                                .font(.caption2).monospacedDigit()
                            Spacer()
                            Text(music.totalTimeString)
                                .font(.caption2).monospacedDigit()
                        }
                        .foregroundStyle(.secondary)
                    }
                }

                // Transport
                HStack(spacing: 24) {
                    Spacer()
                    Button { viewModel.previousTrack() } label: {
                        Image(systemName: AppIcons.backwardFill).font(.title3)
                    }
                    .buttonStyle(.plain)

                    Button { viewModel.togglePlayPause() } label: {
                        Image(systemName: music.isPlaying ? AppIcons.pauseCircleFill : AppIcons.playCircleFill)
                            .font(.system(size: IconSize.hero))
                    }
                    .buttonStyle(.plain)
                    .tint(music.accentColor)

                    Button { viewModel.nextTrack() } label: {
                        Image(systemName: AppIcons.forwardFill).font(.title3)
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
                .frame(maxWidth: .infinity)

                if viewModel.hasConnectedProvider {
                    #if os(macOS)
                    Button {
                        openWindow(id: AppModel.libraryWindowID)
                    } label: {
                        HStack {
                            Label("Change Song", systemImage: AppIcons.musicNoteList)
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Image(systemName: AppIcons.arrowUpRightSquare)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary.opacity(0.4)))
                    }
                    .buttonStyle(.plain)
                    #else
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Browse & Controls")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                        LazyVGrid(
                            columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                            alignment: .leading,
                            spacing: 8
                        ) {
                            musicQuickActionButton(title: "Songs", systemImage: AppIcons.musicNote, tab: .songs)
                            musicQuickActionButton(title: "Playlists", systemImage: AppIcons.musicNoteList, tab: .playlists)
                            musicQuickActionButton(title: "Albums", systemImage: AppIcons.squareStack, tab: .albums)
                            musicQuickActionButton(title: "Reactivity", systemImage: AppIcons.waveformPathEcg, tab: .reactive)
                        }
                    }
                    #endif
                }
            } else {
                // Empty state
                VStack(spacing: 8) {
                    Image(systemName: AppIcons.musicNote)
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("Nothing Playing")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    Text("Connect a music service below")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.indigo.opacity(0.08)))
    }

    #if !os(macOS)
    private func musicQuickActionButton(title: String, systemImage: String, tab: MusicRailSection) -> some View {
        Button {
            effectiveTabSelection.wrappedValue = tab
        } label: {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.caption.weight(.semibold))
                Text(title.localizedDisplay)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary.opacity(0.35)))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.secondary.opacity(0.12), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
    #endif

    private func artPlaceholder(for source: SongSource) -> some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(.quaternary)
            .overlay(
                Image(systemName: source == .appleMusic ? AppIcons.appleLogo : AppIcons.musicNote)
                    .foregroundStyle(source == .appleMusic ? .pink.opacity(0.6) : .secondary)
            )
            .frame(width: 56, height: 56)
    }

    // MARK: - Service Connections

    private var connectionsSection: some View {
        let music = musicService
        return VStack(spacing: 6) {
            HStack {
                Text("Services")
                    .font(.subheadline.bold())
                Spacer()
                Menu {
                    Button {
                        cache.display.showMusicShortcuts.toggle()
                        cache.push(\.showMusicShortcuts, value: cache.display.showMusicShortcuts)
                    } label: {
                        Label(cache.display.showMusicShortcuts ? "Hide Parameter Shortcuts" : "Show Parameter Shortcuts", systemImage: cache.display.showMusicShortcuts ? AppIcons.checkmarkCircleFill : AppIcons.circle)
                    }
                } label: {
                    Label("Settings", systemImage: AppIcons.gearshape)
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            // Dynamic rows for every registered provider
            ForEach(music.providers, id: \.serviceID) { provider in
                serviceRow(provider)
                if provider.serviceID != music.providers.last?.serviceID {
                    Divider()
                }
            }

            Divider()

            ForEach(audioHub.sourceDescriptors.filter { $0.kind == .capture }) { source in
                audioCaptureSourceRow(source)
                if source.id != audioHub.sourceDescriptors.last(where: { $0.kind == .capture })?.id {
                    Divider()
                }
            }

            let mediaContexts = audioHub.sourceDescriptors.filter { $0.kind == .mediaContext }
            if !mediaContexts.isEmpty {
                Divider()
                Text("Media Context")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(mediaContexts) { context in
                    mediaContextRow(context)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.gray.opacity(0.10)))
    }

    /// One data-driven row for any real capture adapter. Adding a USB, file, or
    /// shared-content source now means registering a descriptor with AudioHub;
    /// the music tab does not gain another platform-specific branch.
    private func audioCaptureSourceRow(_ source: AudioSourceDescriptor) -> some View {
        let isStarting = audioHub.isStarting(source.id)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: source.systemImage)
                    .font(.caption)
                    .foregroundStyle(source.isActive ? .green : .secondary)
                Text(source.displayName)
                    .font(.subheadline)
                Spacer()
                Button(source.isActive ? "Stop" : (isStarting ? "Starting…" : "Start")) {
                    toggleAudioSource(source.id, preset: .electronic)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!source.isActive && !audioHub.canStart(source.id))
            }

            if source.id == .microphone {
                Toggle("Start microphone at launch", isOn: $microphoneStartsAtLaunch)
                    .font(.caption)
                    .help("Automatically start microphone input when Threshold opens.")
            }

            if source.id == .systemOutput, source.isActive || systemAudioStartsAtLaunch {
                Toggle("Start system audio at launch", isOn: $systemAudioStartsAtLaunch)
                    .font(.caption)
                    .help("Automatically start listening to system audio when Threshold opens.")
            }

            if let message = source.availability.detail {
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                if source.availability.isUnavailable && audioHub.canOpenSettings(for: source.id) {
                    Button("Open Settings") {
                        audioHub.openSettings(for: source.id)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            } else if let note = audioHub.statusNote(for: source.id) {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                if audioHub.canOpenSettings(for: source.id) {
                    Button("Open Settings") {
                        audioHub.openSettings(for: source.id)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            } else if audioHub.isWaitingForSignal(source.id) {
                Text("Waiting for sound. Play something on this Mac to check it is working.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(source.id == .systemOutput
                     ? "Reacts to whatever is playing on this Mac, in any app. macOS asks for permission the first time. Nothing is recorded."
                     : "Uses microphone permission. Select a system or virtual audio input in device settings when needed.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task {
            await audioHub.refreshAvailability()
        }
    }

    private func descriptor(for sourceID: AudioSourceID) -> AudioSourceDescriptor? {
        audioHub.sourceDescriptors.first { $0.id == sourceID }
    }

    private func mediaContextRow(_ context: AudioSourceDescriptor) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: context.systemImage)
                .font(.caption)
                .foregroundStyle(context.availability.isPolicyBlocked ? .orange : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(context.displayName)
                    .font(.subheadline)
                Text(context.availability.detail ?? String(localized: "Transport and now-playing context; not a raw audio capture source."))
                    .font(.caption2)
                    .foregroundStyle(context.availability.detail == nil ? Color.secondary : Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Text(context.provenance == .metadataSynthetic ? "Metadata" : "Context")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
        }
    }

    private func toggleAudioSource(_ sourceID: AudioSourceID, preset: ReactivityPreset) {
        Task { @MainActor in
            if descriptor(for: sourceID)?.isActive == true {
                await audioHub.stop(sourceID)
            } else if await audioHub.start(sourceID) {
                configureMusicAppVisualizer(using: preset)
            }
        }
    }

    private func configureMusicAppVisualizer(using preset: ReactivityPreset) {
        if cache.display.lightingMode != .visualizer {
            cache.display.lightingMode = .visualizer
            cache.push(\.lightingMode, value: .visualizer)
        }
        if !cache.audioReactive.fractalAudioReactiveEnabled {
            cache.audioReactive.fractalAudioReactiveEnabled = true
            cache.push(\.fractalAudioReactiveEnabled, value: true)
        }
        applyPreset(preset)
    }

    /// A single service connection row — works for any provider.
    private func serviceRow(_ provider: MusicServiceProvider) -> some View {
        HStack {
            Image(systemName: provider.iconName)
                .font(.caption)
                .foregroundStyle(provider.isConnected ? provider.accentColor : .secondary)
            Text(provider.displayName)
                .font(.subheadline)
            Spacer()
            switch provider.connectionStatus {
            case .connected:
                if provider.serviceID == "appleMusic" {
                    Text("Connected")
                        .font(.caption)
                        .foregroundStyle(.green)
                } else {
                    Button("Disconnect") {
                        viewModel.disconnect(provider)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(.red)
                }
            case .error(let msg):
                Text(msg)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(1)
            case .connecting:
                ProgressView()
                    .controlSize(.small)
            case .disconnected:
                Button("Connect") {
                    viewModel.connect(provider)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(provider.accentColor)
            }
        }
    }

    // MARK: - Service Priority

    private var servicePrioritySection: some View {
        let music = musicService
        let order = music.servicePriority

        return VStack(spacing: 6) {
            HStack {
                Text("Fallback Priority")
                    .font(.subheadline.bold())
                Spacer()
                Text("Drag to reorder")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            Text("When a song is attached, playback tries services in this order.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)

            ForEach(Array(order.enumerated()), id: \.element) { idx, serviceID in
                if let provider = music.provider(for: serviceID) {
                    HStack(spacing: 8) {
                        Text("\(idx + 1).")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 20)
                        Image(systemName: provider.iconName)
                            .font(.caption)
                            .foregroundStyle(provider.isConnected ? provider.accentColor : .secondary)
                        Text(provider.displayName)
                            .font(.subheadline)
                        Spacer()
                        Button {
                            music.moveServiceUp(serviceID)
                        } label: {
                            Image(systemName: AppIcons.chevronUp)
                                .font(.caption2)
                        }
                        .disabled(idx == 0)
                        .buttonStyle(.plain)
                        .foregroundStyle(idx == 0 ? .quaternary : .secondary)
                        Button {
                            music.moveServiceDown(serviceID)
                        } label: {
                            Image(systemName: AppIcons.chevronDown)
                                .font(.caption2)
                        }
                        .disabled(idx == order.count - 1)
                        .buttonStyle(.plain)
                        .foregroundStyle(idx == order.count - 1 ? .quaternary : .secondary)
                    }
                    .padding(.vertical, 4)
                    if idx < order.count - 1 {
                        Divider()
                    }
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.gray.opacity(0.08)))
    }

    // MARK: - Unified Library Browser

    // MARK: - Inline Library Sections

    private var librarySongsSection: some View {
        let music = musicService
        let activeID = music.activeProvider?.serviceID
        let songs = viewModel.filteredSongs(for: activeID)
        return libraryPane(
            title: "Songs",
            systemImage: AppIcons.musicNote,
            accent: music.activeProvider?.accentColor ?? .blue,
            isLoading: music.isLibraryLoading(for: activeID),
            errorMessage: music.libraryError(for: activeID),
            isEmpty: songs.isEmpty,
            emptyTitle: "No Songs",
            emptySystemImage: "music.note",
            emptyDescription: "No songs match your search."
        ) {
            ForEach(songs, id: \.id) { track in
                unifiedSongRow(track)
            }
        }
    }

    private var libraryPlaylistsSection: some View {
        let music = musicService
        let activeID = music.activeProvider?.serviceID
        let playlists = viewModel.filteredPlaylists(for: activeID)
        return libraryPane(
            title: "Playlists",
            systemImage: AppIcons.musicNoteList,
            accent: .pink,
            isLoading: music.isLibraryLoading(for: activeID),
            errorMessage: music.libraryError(for: activeID),
            isEmpty: playlists.isEmpty,
            emptyTitle: "No Playlists",
            emptySystemImage: "music.note.list",
            emptyDescription: "No playlists match your search."
        ) {
            ForEach(playlists, id: \.id) { playlist in
                unifiedPlaylistRow(playlist)
            }
        }
    }

    private var libraryAlbumsSection: some View {
        let music = musicService
        let activeID = music.activeProvider?.serviceID
        let albums = viewModel.filteredAlbums(for: activeID)
        return libraryPane(
            title: "Albums",
            systemImage: AppIcons.squareStack,
            accent: .teal,
            isLoading: music.isLibraryLoading(for: activeID),
            errorMessage: music.libraryError(for: activeID),
            isEmpty: albums.isEmpty,
            emptyTitle: "No Albums",
            emptySystemImage: "square.stack",
            emptyDescription: "No albums match your search."
        ) {
            ForEach(albums, id: \.id) { album in
                unifiedAlbumRow(album)
            }
        }
    }

    private func libraryPane<Rows: View>(
        title: String,
        systemImage: String,
        accent: Color,
        isLoading: Bool,
        errorMessage: String?,
        isEmpty: Bool,
        emptyTitle: String,
        emptySystemImage: String,
        emptyDescription: String,
        @ViewBuilder rows: () -> Rows
    ) -> some View {
        let music = musicService
        let activeID = music.activeProvider?.serviceID
        return VStack(alignment: .leading, spacing: 10) {
            libraryPaneHeader(title: title, systemImage: systemImage, accent: accent)

            if isLoading {
                Spacer(minLength: 0)
                ProgressView("Loading library…")
                    .font(.caption)
                    .frame(maxWidth: .infinity)
                Spacer(minLength: 0)
            } else if let errorMessage {
                Spacer(minLength: 0)
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .center)
                Spacer(minLength: 0)
            } else if isEmpty {
                ContentUnavailableView(emptyTitle.localizedDisplay, systemImage: emptySystemImage,
                                       description: Text(emptyDescription.localizedDisplay))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(spacing: 6) {
                        rows()
                    }
                    .padding(.bottom, 10)
                }
                .frame(maxHeight: .infinity)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(accent.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(accent.opacity(0.16), lineWidth: 1)
        )
        .onAppear {
            if music.librarySongs(for: activeID).isEmpty,
               !music.isLibraryLoading(for: activeID) {
                viewModel.refreshLibrary()
            }
        }
    }

    private func libraryPaneHeader(title: String, systemImage: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.caption)
                    .foregroundStyle(accent)
                Text(title.localizedDisplay)
                    .font(.subheadline.bold())
                Spacer()
                if let serviceName = musicService.activeProvider?.displayName {
                    Text(serviceName)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(accent.opacity(0.14)))
                }
            }

            HStack(spacing: 8) {
                TextField("Search", text: librarySearchBinding)
                    .textFieldStyle(.roundedBorder)
                Button { viewModel.refreshLibrary() } label: {
                    Image(systemName: AppIcons.arrowClockwise)
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(accent)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(.ultraThinMaterial))
    }

    // MARK: - Unified Library Rows

    private func unifiedSongRow(_ track: UnifiedTrack) -> some View {
        libraryItemRow(title: track.title, subtitle: track.artist, artworkURL: track.artworkURL,
                       icon: AppIcons.musicNote, detail: track.durationSeconds > 0 ? track.durationString : nil) {
            viewModel.playSong(track)
        }
    }

    private func unifiedPlaylistRow(_ playlist: UnifiedPlaylist) -> some View {
        libraryItemRow(title: playlist.name, subtitle: playlist.ownerName, artworkURL: playlist.artworkURL,
                       icon: AppIcons.musicNoteList, detail: "\(playlist.trackCount)") {
            viewModel.playPlaylist(playlist)
        }
    }

    private func unifiedAlbumRow(_ album: UnifiedAlbum) -> some View {
        libraryItemRow(title: album.title, subtitle: album.artist, artworkURL: album.artworkURL,
                       icon: AppIcons.squareStack, detail: "\(album.trackCount)") {
            viewModel.playAlbum(album)
        }
    }

    /// Shared native row chrome; each collection keeps its own playback action.
    private func libraryItemRow(title: String, subtitle: String?, artworkURL: URL?, icon: String,
                                detail: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let url = artworkURL {
                    AsyncImage(url: url) { image in
                        image.resizable().aspectRatio(contentMode: .fill)
                    } placeholder: {
                        Image(systemName: icon).font(.caption2).foregroundStyle(.secondary)
                    }
                    .frame(width: 28, height: 28)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                } else {
                    Image(systemName: icon).font(.caption2).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.caption).lineLimit(1)
                    if let subtitle {
                        Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
                if let detail { Text(detail).font(.caption2).foregroundStyle(.tertiary) }
            }
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.4)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Audio Reactivity

    private var reactivitySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if cache.audioReactive.fractalAudioReactiveEnabled {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Mapped Parameters")
                            .font(.subheadline.bold())
                        Spacer()

                        Menu {
                            Section("Built-In Presets") {
                                ForEach(ReactivityPreset.allCases, id: \.self) { preset in
                                    Button {
                                        applyPreset(preset)
                                    } label: {
                                        HStack(spacing: 8) {
                                            Label(preset.rawValue.localizedDisplay, systemImage: preset.icon)
                                            if preset.hasFlashingRisk {
                                                FlashingLightIndicator()
                                            }
                                        }
                                    }
                                }
                            }

                            if !cache.audioReactive.musicReactiveMappings.isEmpty {
                                Divider()
                                Button("Clear Mappings", role: .destructive) {
                                    cache.setMusicReactiveMappings([])
                                }
                            }
                        } label: {
                            Label("Presets", systemImage: AppIcons.sparkles)
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Text("\(activeMusicPermutationCount) active")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    // Flowed directly into the outer ScrollView (line ~161) — no nested
                    // same-axis scroll. LazyVStack, NOT VStack: users can add many mappings,
                    // and a plain VStack hosts every card's segmented Pickers synchronously
                    // when the tab opens, which HANGS on a long list. Lazy hosts only visible
                    // cards. (Remaining scroll cost is re-hosting the AppKit segmented Pickers
                    // as cards scroll in; the real fix is lighter pure-SwiftUI segments.)
                    LazyVStack(spacing: 8) {
                        ForEach(Array(cache.audioReactive.musicReactiveMappings.enumerated()), id: \.element.id) { index, mapping in
                            VStack(spacing: 4) {
                                HStack(spacing: 8) {
                                    Image(systemName: mapping.target.icon(for: cache.fractalType))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)

                                    Text(mappingDisplayName(mapping))
                                        .font(.caption.bold())

                                    if mapping.hasFlashingRisk {
                                        FlashingLightIndicator()
                                            .help("Can produce flashing or rapidly changing light.")
                                    }

                                    Spacer()

                                    isolationPreviewControl(for: mapping)
                                }

                                if canEditMappingTarget(mapping.target) {
                                    // Side by side when the card is wide enough for
                                    // both at their natural width; stacked otherwise.
                                    ViewThatFits(in: .horizontal) {
                                        HStack(spacing: 8) {
                                            mappingSourcePicker(index)
                                            mappingCurvePicker(index)
                                        }
                                        VStack(spacing: 4) {
                                            mappingSourcePicker(index)
                                            mappingCurvePicker(index)
                                        }
                                    }

                                    if (mappingAt(index)?.responseCurve ?? .drift) == .hybrid {
                                        sliderRow(label: "Living", value: Binding(
                                            get: { mappingAt(index)?.hybridCombo ?? 0.35 },
                                            set: { newValue in updateMapping(index) { $0.hybridCombo = newValue; $0.sanitizeInPlace() } }
                                        ), range: 0...1)
                                    }

                                    sliderRow(label: "Intensity", value: Binding(
                                        get: { mappingAt(index)?.amount ?? 1.0 },
                                        set: { newValue in updateMapping(index) { $0.amount = newValue; $0.sanitizeInPlace() } }
                                    ), range: 0...3)

                                    sliderRow(label: "Input Scale", value: Binding(
                                        get: { mappingAt(index)?.inputScale ?? 1.0 },
                                        set: { newValue in
                                            updateMapping(index) { $0.inputScale = newValue; $0.sanitizeInPlace() }
                                        }
                                    ), range: 0...3)

                                    sliderRow(label: "Input Offset", value: Binding(
                                        get: { mappingAt(index)?.inputOffset ?? 0.0 },
                                        set: { newValue in
                                            updateMapping(index) { $0.inputOffset = newValue; $0.sanitizeInPlace() }
                                        }
                                    ), range: -1...1)

                                    sliderRow(label: "Smooth", value: Binding(
                                        get: { mappingAt(index)?.smoothingWindow ?? 0.0 },
                                        set: { newValue in updateMapping(index) { $0.smoothingWindow = newValue; $0.sanitizeInPlace() } }
                                    ), range: 0...2)
                                } else {
                                    Label("Map this transformation to unlock its audio mapping",
                                          systemImage: "lock")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }

                                // Remove control: comfortably sized and bottom-leading so it's
                                // an easy tap target and stays clear of the right-edge scrollbar.
                                HStack(spacing: 8) {
                                    Button(role: .destructive) {
                                        removeMapping(at: index)
                                    } label: {
                                        Label("Remove", systemImage: AppIcons.trash)
                                            .font(.caption.weight(.semibold))
                                            .padding(.horizontal, 4)
                                            .padding(.vertical, 2)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .tint(.red)

                                    Spacer()
                                }
                                .padding(.top, 4)
                            }
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.22)))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .strokeBorder(Color.purple, lineWidth: 2)
                                    .opacity(highlightedMappingID == mapping.id ? 1 : 0)
                            )
                            .id(mapping.id)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .top)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.purple.opacity(0.10)))
            } else {
                Text("Enable React to Audio above to start parameter mappings.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.gray.opacity(0.10)))
            }
        }
    }

    /// A press-and-hold audition: the mapping is isolated only for the active
    /// press, while the surrounding controls fade away to expose its visual
    /// effect in the renderer.
    private func isolationPreviewControl(for mapping: MusicReactiveMapping) -> some View {
        Label("Hold to Isolate", systemImage: "scope")
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .contentShape(RoundedRectangle(cornerRadius: 6))
            .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.5)))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color.secondary.opacity(0.24), lineWidth: 1)
            )
            .onLongPressGesture(
                minimumDuration: 0,
                maximumDistance: .infinity,
                pressing: { isPressed in
                    if isPressed {
                        beginIsolationPreview(for: mapping.id)
                    } else {
                        endIsolationPreview()
                    }
                },
                perform: {}
            )
            .accessibilityLabel("Preview \(mappingDisplayName(mapping)) in isolation")
            .accessibilityHint("Touch and hold to show only this mapping's visual effect; release to return to the controls.")
            .help("Hold to mute other reactive effects and preview this mapping in the renderer. Release to return to the controls.")
    }

    private func beginIsolationPreview(for mappingID: UUID) {
        guard heldIsolationMappingID == nil,
              cache.setMusicReactiveIsolation(mappingID) else { return }
        heldIsolationMappingID = mappingID
        appModel.isAudioReactivityIsolationPreviewActive = true
    }

    private func endIsolationPreview() {
        guard heldIsolationMappingID != nil else { return }
        cache.setMusicReactiveIsolation(nil)
        heldIsolationMappingID = nil
        appModel.isAudioReactivityIsolationPreviewActive = false
    }

    // MARK: - Audio Target Assignment

    /// The live stack is the source of this UI. Each field comes from the
    /// transform's `WarpDescriptor`, so a newly authored transform parameter is
    /// automatically offered here without a matching Music-tab edit.
    private var transformAudioAssignments: [TransformAudioAssignment] {
        // `spaceWarpStack` deliberately skips Observation during slider drags;
        // this revision changes only when a field list can change (add/remove,
        // reorder, or transform kind), which is exactly what this strip needs.
        _ = cache.spaceWarpStructureRevision
        let stack = cache.spaceWarpStack
        return stack.enumerated().compactMap { slot, op in
            guard MusicReactiveTarget.allSpaceWarpCases.indices.contains(slot) else { return nil }
            let target = MusicReactiveTarget.allSpaceWarpCases[slot]
            guard canEditMappingTarget(target) else { return nil }
            return TransformAudioAssignment(
                slot: slot,
                opID: op.id,
                kind: op.kind,
                fields: op.musicFieldDescriptors
            )
        }
    }

    /// Formula-param slots of the current fractal type. These are exposed as
    /// direct toggles (like transform fields) instead of living in Add Control.
    private var formulaAudioTargets: [MusicReactiveTarget] {
        MusicReactiveTarget.availableCases(for: cache.fractalType).filter {
            $0.isFormulaParam && canEditMappingTarget($0)
        }
    }

    private var showsAudioTargets: Bool {
        cache.audioReactive.fractalAudioReactiveEnabled
            && (!transformAudioAssignments.isEmpty || !formulaAudioTargets.isEmpty)
    }

    /// Audio Targets fixed above the mapping list (non-phone). Sized to its
    /// content up to a cap, then scrolls internally.
    private var pinnedAudioTargetsSection: some View {
        ScrollView(.vertical, showsIndicators: true) {
            audioTargetsSection
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                    audioTargetsContentHeight = $0
                }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(max(audioTargetsContentHeight, 1), 240))
    }

    /// One audio-drivable parameter shown as a chip in Audio Targets.
    private struct AudioTargetChip: Identifiable {
        let id: String
        let label: String
        let key: MusicReactiveMappingKey
        let showsFlashingWarning: Bool
        let accessibilityName: String
        let setMapped: (Bool) -> Void
    }

    /// A titled run of chips (the fractal's formula params, or one transform).
    private struct AudioTargetChipGroup: Identifiable {
        let id: String
        let title: String
        let systemImage: String
        let chips: [AudioTargetChip]
    }

    private var audioTargetChipGroups: [AudioTargetChipGroup] {
        var groups: [AudioTargetChipGroup] = []
        let formulaTargets = formulaAudioTargets
        if !formulaTargets.isEmpty {
            groups.append(AudioTargetChipGroup(
                id: "formula",
                title: cache.fractalType.displayName,
                systemImage: AppIcons.function,
                chips: formulaTargets.map { target in
                    let name = target.displayName(for: cache.fractalType)
                    return AudioTargetChip(
                        id: target.rawValue,
                        label: name,
                        key: MusicReactiveMappingKey(target: target),
                        showsFlashingWarning: target.hasFlashingRisk,
                        accessibilityName: name,
                        setMapped: { setFormulaMapping(target, isMapped: $0) })
                }))
        }
        for assignment in transformAudioAssignments {
            groups.append(AudioTargetChipGroup(
                id: assignment.opID.uuidString,
                title: "\(assignment.slot + 1). \(assignment.kind.displayName)",
                systemImage: assignment.kind.icon,
                chips: assignment.fields.map { field in
                    AudioTargetChip(
                        id: "\(assignment.opID.uuidString)/\(field.id)",
                        label: field.label,
                        key: assignment.mappingKey(for: field.field),
                        showsFlashingWarning: false,
                        accessibilityName: "\(assignment.kind.displayName) \(field.label)",
                        setMapped: { setTransformMapping(assignment, field: field.field, isMapped: $0) })
                }))
        }
        return groups
    }

    /// Overview of which transform fields and fractal params are driven by
    /// audio, as one wrapping flow of split chips: the name toggles the
    /// mapping, and a mapped chip's › jumps to its card in the list below.
    private var audioTargetsSection: some View {
        let groups = audioTargetChipGroups
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Label("Audio Targets", systemImage: AppIcons.waveformPathEcg)
                    .font(.caption.weight(.semibold))
                Spacer(minLength: 4)
                Text("Name: toggle · ›: go to card")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            WrappingFlowLayout(spacing: 4, lineSpacing: 4) {
                ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                    // The group label (and the divider before it) stays glued to
                    // its first chip so it never ends a line on its own.
                    HStack(spacing: 4) {
                        if index > 0 {
                            Rectangle()
                                .fill(.secondary.opacity(0.4))
                                .frame(width: 1, height: 14)
                                .padding(.horizontal, 2)
                        }
                        Label(group.title, systemImage: group.systemImage)
                            .labelStyle(AudioTargetGroupLabelStyle())
                            .font(.caption2.weight(.semibold))
                            .lineLimit(1)
                            .fixedSize()
                        if let first = group.chips.first {
                            audioTargetChip(first)
                        }
                    }
                    ForEach(group.chips.dropFirst()) { chip in
                        audioTargetChip(chip)
                    }
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.indigo.opacity(0.08)))
    }

    /// Split chip: the name toggles the audio mapping; once mapped, a › segment
    /// appears that scrolls the list to the mapping's card.
    private func audioTargetChip(_ chip: AudioTargetChip) -> some View {
        let mappingID = cache.audioReactive.musicReactiveMappings.first { $0.identityKey == chip.key }?.id
        let isMapped = mappingID != nil
        return HStack(spacing: 0) {
            Button {
                chip.setMapped(!isMapped)
            } label: {
                HStack(spacing: 3) {
                    if isMapped {
                        Image(systemName: AppIcons.waveform)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Color.purple)
                    }
                    Text(chip.label.localizedDisplay)
                        .font(.caption.weight(isMapped ? .semibold : .regular))
                        .lineLimit(1)
                    if chip.showsFlashingWarning {
                        FlashingLightIndicator()
                    }
                }
                .padding(.leading, 8)
                .padding(.trailing, isMapped ? 6 : 8)
                .frame(minHeight: 22)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(chip.accessibilityName)
            .accessibilityValue(isMapped ? "Mapped to audio" : "Not mapped")
            .accessibilityHint(isMapped ? "Removes the audio mapping" : "Maps to audio")

            if let mappingID {
                Rectangle()
                    .fill(Color.purple.opacity(0.4))
                    .frame(width: 1)
                    .padding(.vertical, 4)
                Button {
                    jumpToMapping(mappingID)
                } label: {
                    Image(systemName: AppIcons.chevronRight)
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color.purple)
                        .padding(.horizontal, 6)
                        .frame(minHeight: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Show this mapping in the list below")
                .accessibilityLabel("Show \(chip.accessibilityName) mapping")
            }
        }
        .fixedSize()
        .background(Capsule().fill(isMapped ? Color.purple.opacity(0.18) : Color.secondary.opacity(0.16)))
        .overlay(Capsule().strokeBorder(isMapped ? Color.purple.opacity(0.55) : Color.clear, lineWidth: 1))
        .animation(.easeOut(duration: 0.15), value: isMapped)
    }

    /// Scrolls the mapping list to a card and briefly highlights it.
    private func jumpToMapping(_ id: UUID) {
        scrollToMappingID = id
        highlightedMappingID = id
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.2))
            if highlightedMappingID == id {
                withAnimation(.easeOut(duration: 0.3)) { highlightedMappingID = nil }
            }
        }
    }

    private func setFormulaMapping(_ target: MusicReactiveTarget, isMapped: Bool) {
        let key = MusicReactiveMappingKey(target: target)
        if isMapped {
            addMapping(target)
        } else {
            var mappings = cache.audioReactive.musicReactiveMappings
            guard mappings.contains(where: { $0.identityKey == key }) else { return }
            mappings.removeAll { $0.identityKey == key }
            cache.setMusicReactiveMappings(mappings)
        }
    }

    private func setTransformMapping(_ assignment: TransformAudioAssignment,
                                     field: SpaceWarpField,
                                     isMapped: Bool) {
        let target = assignment.target
        guard canEditMappingTarget(target) else { return }

        let key = assignment.mappingKey(for: field)
        if isMapped {
            addMapping(target, spaceWarpField: field)
        } else {
            var mappings = cache.audioReactive.musicReactiveMappings
            guard mappings.contains(where: { $0.identityKey == key }) else { return }
            mappings.removeAll { $0.identityKey == key }
            cache.setMusicReactiveMappings(mappings)
        }
    }

    private func mappingDisplayName(_ mapping: MusicReactiveMapping) -> String {
        guard let slot = mapping.target.spaceWarpSlot,
              cache.spaceWarpStack.indices.contains(slot) else {
            return mapping.target.displayName(for: cache.fractalType)
        }
        let kind = cache.spaceWarpStack[slot].kind
        return "\(kind.displayName) · \(kind.musicFieldLabel(mapping.spaceWarpField))"
    }

    private func applyPreset(_ preset: ReactivityPreset) {
        // Core sensitivity settings
        let s = preset.settings
        cache.audioReactive.fractalAudioAmount = s.audioAmount
        cache.audioReactive.fractalBeatPunch = s.beatPunch
        cache.audioReactive.fractalAudioDamping = s.audioDamping
        cache.audioReactive.bassSensitivity = s.bassSensitivity
        cache.audioReactive.midSensitivity = s.midSensitivity
        cache.audioReactive.trebleSensitivity = s.trebleSensitivity
        cache.audioReactive.beatSensitivity = s.beatSensitivity
        cache.push(\.fractalAudioAmount, value: s.audioAmount)
        cache.push(\.fractalBeatPunch, value: s.beatPunch)
        cache.push(\.fractalAudioDamping, value: s.audioDamping)
        cache.push(\.bassSensitivity, value: s.bassSensitivity)
        cache.push(\.midSensitivity, value: s.midSensitivity)
        cache.push(\.trebleSensitivity, value: s.trebleSensitivity)
        cache.push(\.beatSensitivity, value: s.beatSensitivity)
        
        let mappings = preset.defaultMappings(for: cache.fractalType).filter {
            canEditMappingTarget($0.target)
        }
        cache.setMusicReactiveMappings(mappings)
    }

    private var availableMappingTargetsToAdd: [MusicReactiveTarget] {
        let existing = Set(cache.audioReactive.musicReactiveMappings.map(\.identityKey))
        // Transform fields and fractal formula params have their own direct
        // toggle chips (Audio Targets). Add Control remains for global controls.
        return MusicReactiveTarget.availableCases(for: cache.fractalType).filter {
            !$0.isFormulaParam
                && !existing.contains(MusicReactiveMappingKey(target: $0))
                && canEditMappingTarget($0)
        }
    }

    /// Source-picker options for one mapping card: the fixed audio-source set
    /// (`MusicReactiveSource.pickerCases`), plus the card's current source when
    /// it is a legacy finger-pinch input. Scenes saved while pinch sources were
    /// offered keep rendering (and stay switchable) without the picker ever
    /// presenting gesture sources as options for new mappings.
    private func sourceOptions(for mapping: MusicReactiveMapping?) -> [MusicReactiveSource] {
        let base = MusicReactiveSource.pickerCases
        guard let mapping, mapping.source.isFingerInput, !base.contains(mapping.source) else {
            return base
        }
        return base + [mapping.source]
    }

    private func canEditMappingTarget(_ target: MusicReactiveTarget) -> Bool {
        guard let slot = target.spaceWarpSlot else { return true }
        guard cache.spaceWarpStack.indices.contains(slot) else { return false }
        return TransformationAccessPolicy.canInteract(
            withRawKindID: cache.spaceWarpStack[slot].type,
            mode: transformationExperienceMode,
            mappedIDs: mappedTransformationIDs
        )
    }

    private func mappingAt(_ index: Int) -> MusicReactiveMapping? {
        guard cache.audioReactive.musicReactiveMappings.indices.contains(index) else { return nil }
        return cache.audioReactive.musicReactiveMappings[index]
    }

    private func updateMapping(_ index: Int, mutate: (inout MusicReactiveMapping) -> Void) {
        guard cache.audioReactive.musicReactiveMappings.indices.contains(index) else { return }
        var mappings = cache.audioReactive.musicReactiveMappings
        guard canEditMappingTarget(mappings[index].target) else { return }
        mutate(&mappings[index])
        mappings[index].sanitizeInPlace()
        cache.setMusicReactiveMappings(mappings)
    }

    private func addMapping(_ target: MusicReactiveTarget,
                            spaceWarpField: SpaceWarpField = .strength) {
        var mappings = cache.audioReactive.musicReactiveMappings
        let key = MusicReactiveMappingKey(target: target, spaceWarpField: spaceWarpField)
        guard canEditMappingTarget(target),
              !mappings.contains(where: { $0.identityKey == key }) else { return }
        var mapping = target.defaultMapping(
            for: cache.fractalType,
            enabled: true,
            spaceWarpField: spaceWarpField
        )
        // Newly added controls default to Follow (the calm, drift response).
        mapping.responseCurve = .drift
        // Newest mapping goes first so it's visible without scrolling.
        mappings.insert(mapping, at: 0)
        cache.setMusicReactiveMappings(mappings)
    }

    private func removeMapping(at index: Int) {
        guard cache.audioReactive.musicReactiveMappings.indices.contains(index) else { return }
        var mappings = cache.audioReactive.musicReactiveMappings
        mappings.remove(at: index)
        cache.setMusicReactiveMappings(mappings)
    }

    // MARK: - Level Meters

    private var levelMeters: some View {
        // 20 Hz rather than display-rate (~90 Hz): audio level bars read perfectly
        // smooth at 20 Hz, and a full-rate redraw of these meters while the window is
        // open spends GPU/CPU that the immersive raymarch needs on this device.
        TimelineView(.periodic(from: .now, by: 1.0 / 20.0)) { _ in
            // Read the hub snapshot directly rather than renderSettings: the
            // snapshot stays live (hub fallback timer) even when rendering is
            // paused or the visuals aren't in an audio-reactive mode. Apply
            // the same sensitivity scaling the renderer applies, so the
            // meters show the signal that actually drives the visuals.
            let mixed = audioHub.latestSnapshot().mixed
            let reactive = cache.audioReactive
            VStack(alignment: .leading, spacing: 8) {
                Text("Audio Levels")
                    .font(.caption2.bold())
                    .foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    meterBar(label: "Bass",
                             level: AudioBandMapping.scaledLevel(mixed.bass, sensitivity: reactive.bassSensitivity),
                             color: .red)
                    meterBar(label: "Mid",
                             level: AudioBandMapping.scaledLevel(mixed.mid, sensitivity: reactive.midSensitivity),
                             color: .green)
                    meterBar(label: "Treble",
                             level: AudioBandMapping.scaledLevel(mixed.treble, sensitivity: reactive.trebleSensitivity),
                             color: .blue)
                    meterBar(label: "Drop",
                             level: AudioBandMapping.scaledLevel(mixed.onset, sensitivity: reactive.beatSensitivity),
                             color: .purple)
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12).fill(.ultraThinMaterial))
        }
    }

    // MARK: - Helpers

    private func mappingSourcePicker(_ index: Int) -> some View {
        mappingPicker("Source", options: sourceOptions(for: mappingAt(index)), selection: Binding(
            get: { mappingAt(index)?.source ?? .composite },
            set: { newValue in updateMapping(index) { $0.source = newValue } }
        ), name: \.displayName) { Text($0.displayName) }
    }

    private func mappingCurvePicker(_ index: Int) -> some View {
        mappingPicker("Curve", options: ResponseCurve.pickerCases, selection: Binding(
            get: { mappingAt(index)?.responseCurve ?? .drift },
            set: { newValue in updateMapping(index) { $0.responseCurve = newValue } }
        ), name: \.displayName) { Label($0.displayName, systemImage: $0.icon) }
    }

    /// The mapping cards sit in a lazy list, where the Mac's segmented control
    /// can stop the app (see SegmentRow).
    private func mappingPicker<Value: Hashable, Option: View>(
        _ title: LocalizedStringKey, options: [Value], selection: Binding<Value>,
        name: @escaping (Value) -> String, @ViewBuilder option: @escaping (Value) -> Option
    ) -> some View {
        #if os(macOS)
        SegmentRow(title: title, options: options, selection: selection, name: name)
        #else
        Picker(title, selection: selection) {
            ForEach(options, id: \.self) { option($0).tag($0) }
        }
        .pickerStyle(.segmented)
        #endif
    }

    private func sliderRow(label: String, value: Binding<Float>, range: ClosedRange<Float>,
                           showsFlashingWarning: Bool = false, display: String? = nil,
                           entry: ParameterValueEntry? = .percent) -> some View {
        #if os(iOS)
        ParameterSlider(value: value, in: range, title: label,
                        display: display ?? (Double(Int(value.wrappedValue * 100)) / 100).formatted(.percent.precision(.fractionLength(0))),
                        showsFlashingWarning: showsFlashingWarning, entry: entry)
        #else
        HStack {
            HStack(spacing: 6) {
                Text(label.localizedDisplay)
                    .font(.caption)
                if showsFlashingWarning {
                    FlashingLightIndicator()
                        .help("Can produce flashing or rapidly changing light.")
                }
            }
            .frame(width: 96, alignment: .leading)
            ParameterSlider(value: value, in: range, title: label,
                            display: display ?? (Double(Int(value.wrappedValue * 100)) / 100).formatted(.percent.precision(.fractionLength(0))), entry: entry)
        }
        #endif
    }

    private func meterBar(label: String, level: Float, color: Color) -> some View {
        VStack(spacing: 3) {
            GeometryReader { geo in
                ZStack(alignment: .bottom) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(color.opacity(0.12))
                    RoundedRectangle(cornerRadius: 3)
                        .fill(color)
                        .frame(height: geo.size.height * CGFloat(min(1.0, level)))
                }
            }
            .frame(height: 50)
            Text(label.localizedDisplay)
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

#if DEBUG
@MainActor
private final class PreviewMusicProvider: MusicServiceProvider {
    let serviceID: String
    let displayName: String
    let iconName: String
    let accentColor: Color

    var connectionStatus: MusicServiceConnectionStatus
    var nowPlaying: UnifiedTrack?
    var isPlaying: Bool

    var progressFraction: Float = 0.45
    var currentTimeString: String = "1:12"
    var totalTimeString: String = "3:40"

    var librarySongs: [UnifiedTrack] = []
    var libraryPlaylists: [UnifiedPlaylist] = []
    var libraryAlbums: [UnifiedAlbum] = []
    var isLibraryLoading: Bool = false
    var libraryError: String?

    var bassLevel: Float = 0.2
    var midLevel: Float = 0.35
    var trebleLevel: Float = 0.45
    var beatIntensity: Float = 0.4
    var overallLevel: Float = 0.33

    init(serviceID: String,
         displayName: String,
         iconName: String,
         accentColor: Color,
         connectionStatus: MusicServiceConnectionStatus,
         nowPlaying: UnifiedTrack? = nil,
         isPlaying: Bool = false,
         libraryError: String? = nil) {
        self.serviceID = serviceID
        self.displayName = displayName
        self.iconName = iconName
        self.accentColor = accentColor
        self.connectionStatus = connectionStatus
        self.nowPlaying = nowPlaying
        self.isPlaying = isPlaying
        self.libraryError = libraryError
    }

    func connect() { connectionStatus = .connected }
    func disconnect() { connectionStatus = .disconnected }
    func togglePlayPause() async { isPlaying.toggle() }
    func next() async {}
    func previous() async {}
    func seek(fraction: Float) async {}
    func refreshLibrary() async {}
    func playSong(_ track: UnifiedTrack) async { nowPlaying = track; isPlaying = true }
    func playSongByNativeID(_ nativeID: String) async -> Bool { true }
    func playPlaylist(_ playlist: UnifiedPlaylist, shuffle: Bool) async {}
    func playAlbum(_ album: UnifiedAlbum, shuffle: Bool) async {}
    func fetchPlaylistTracks(_ playlist: UnifiedPlaylist) async -> [UnifiedTrack] { [] }
    func searchTrack(title: String, artist: String) async -> UnifiedTrack? { nil }
    func updateFrame() {}
}

@MainActor
private struct MusicTabPreviewHarness: View {
    @State private var cache = ControlStateStore()

    let musicService: MusicService
    let audioHub: AudioHub
    let title: String

    init(musicService: MusicService, title: String) {
        self.musicService = musicService
        self.audioHub = AudioHub(microphoneAnalyzer: AudioAnalyzer(),
                                 appleMusicManager: musicService.appleMusic)
        self.title = title
    }

    var body: some View {
        VStack(alignment: .leading) {
            Text(title)
                .font(.headline)
                .padding(.horizontal, 16)
                .padding(.top, 12)
            MusicTabContent(
                cache: cache,
                musicService: musicService,
                audioHub: audioHub,
                renderSettings: RenderSettings()
            )
        }
        .frame(width: 460, height: 860)
    }
}

#Preview("No providers") {
    MusicTabPreviewHarness(
        musicService: MusicService(previewProviders: []),
        title: "No Connected Providers"
    )
}

#Preview("One provider") {
    let track = UnifiedTrack(
        id: "song-1",
        serviceID: "appleMusic",
        title: "Threshold Pulse",
        artist: "Codex",
        album: "Raymarch Dreams",
        artworkURL: nil,
        durationSeconds: 220
    )
    let provider = PreviewMusicProvider(
        serviceID: "appleMusic",
        displayName: "Apple Music",
        iconName: "apple.logo",
        accentColor: .pink,
        connectionStatus: .connected,
        nowPlaying: track,
        isPlaying: true
    )
    MusicTabPreviewHarness(
        musicService: MusicService(previewProviders: [provider], preferredServiceID: provider.serviceID),
        title: "Single Connected Provider"
    )
}

#Preview("Multiple providers") {
    let apple = PreviewMusicProvider(
        serviceID: "appleMusic",
        displayName: "Apple Music",
        iconName: "apple.logo",
        accentColor: .pink,
        connectionStatus: .connected,
        nowPlaying: UnifiedTrack(id: "song-2", serviceID: "appleMusic", title: "Synth Bloom", artist: "Skyline", album: "A", artworkURL: nil, durationSeconds: 210),
        isPlaying: true
    )
    let spotify = PreviewMusicProvider(
        serviceID: "spotify",
        displayName: "Spotify",
        iconName: "waveform",
        accentColor: .green,
        connectionStatus: .connected
    )
    MusicTabPreviewHarness(
        musicService: MusicService(previewProviders: [apple, spotify], preferredServiceID: apple.serviceID),
        title: "Multiple Connected Providers"
    )
}

#Preview("Disconnected + Error") {
    let disconnected = PreviewMusicProvider(
        serviceID: "appleMusic",
        displayName: "Apple Music",
        iconName: "apple.logo",
        accentColor: .pink,
        connectionStatus: .disconnected
    )
    let errorProvider = PreviewMusicProvider(
        serviceID: "spotify",
        displayName: "Spotify",
        iconName: "waveform",
        accentColor: .green,
        connectionStatus: .error("Token expired"),
        libraryError: "Refresh failed"
    )
    MusicTabPreviewHarness(
        musicService: MusicService(previewProviders: [disconnected, errorProvider]),
        title: "Disconnected / Error States"
    )
}
#endif

/// Body of the "Add Music Control" popover.
///
/// Extracted into its own view so that expanding/collapsing a category mutates
/// *this* view's local `@State`, not the presenting `MusicTabView`. That matters
/// on macOS: when the disclosure state lived on the parent, every tap re-rendered
/// the popover's anchor button and AppKit dismissed the popover before the user
/// could pick a parameter. Owning the state here keeps the anchor stable, so the
/// popover stays open while the user browses. It also resets to all-collapsed
/// automatically on each present (fresh `@State` per instance).
private struct VisualizationAddPopover: View {
    let available: [MusicReactiveTarget]
    let fractalType: FractalModelType
    let onPick: (MusicReactiveTarget) -> Void
    let onClose: () -> Void

    @State private var expandedSections: Set<String> = []

    var body: some View {
        let formulaTargets = available.filter { $0.isFormulaParam }
        let universalTargets = available.filter { !$0.isFormulaParam }

        return AutoExpandingPopover(idealWidth: 300, maxHeight: 460, reservesMaxHeight: true) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Add Music Control")
                        .font(.title3.bold())
                    Spacer()
                    Button(action: onClose) {
                        Image(systemName: AppIcons.xmarkCircleFill)
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }

                if available.isEmpty {
                    Text("All targets added")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Pick a category, then a parameter to map.")
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    // Plain VStack (no inner ScrollView): AutoExpandingPopover grows
                    // the whole popover as categories expand, so revealed rows become
                    // fully visible, and only caps + scrolls past maxHeight.
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(MusicReactiveTargetCategory.universalOrder, id: \.self) { category in
                            let targets = universalTargets.filter { $0.category == category }
                            if !targets.isEmpty {
                                disclosure(title: category.rawValue, systemImage: category.icon, targets: targets)
                            }
                        }

                        if !formulaTargets.isEmpty {
                            disclosure(title: String(localized: "\(fractalType.displayName) Params"),
                                       systemImage: AppIcons.function,
                                       targets: formulaTargets)
                        }
                    }
                }
            }
        }
    }

    /// One collapsible category. Custom disclosure (not `DisclosureGroup`) so the
    /// entire header row — label, count, chevron — toggles expansion.
    @ViewBuilder
    private func disclosure(title: String, systemImage: String, targets: [MusicReactiveTarget]) -> some View {
        let isExpanded = expandedSections.contains(title)

        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    if isExpanded { expandedSections.remove(title) } else { expandedSections.insert(title) }
                }
            } label: {
                HStack(spacing: 8) {
                    Label(title.localizedDisplay, systemImage: systemImage)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer()
                    Text("\(targets.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.tertiary)
                    Image(systemName: AppIcons.chevronRight)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())   // whole row is the tap target
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(targets, id: \.self) { target in
                        Button { onPick(target) } label: {
                            HStack(spacing: 8) {
                                Label(target.displayName(for: fractalType),
                                      systemImage: target.icon(for: fractalType))
                                    .font(.callout)
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                if target.hasFlashingRisk {
                                    FlashingLightIndicator()
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.22)))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 2)
            }
        }
    }
}

/// Compact icon + title for an Audio Targets group label.
private struct AudioTargetGroupLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon.foregroundStyle(.secondary)
            configuration.title
        }
    }
}

/// Left-aligned wrapping layout (CSS flex-wrap): places subviews in rows and
/// starts a new row when the next one would exceed the proposed width.
struct WrappingFlowLayout: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, maxWidth: proposal.width ?? .infinity)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(subviews, maxWidth: bounds.width) {
            var x = bounds.minX
            for (index, size) in zip(row.indices, row.sizes) {
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2),
                                      proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var sizes: [CGSize] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, maxWidth: CGFloat) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            if !row.indices.isEmpty && needed > maxWidth {
                rows.append(row)
                row = Row()
            }
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
            row.sizes.append(size)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}

// MARK: - Quick Mix controls

/// A value you change by dragging sideways anywhere on the field; the fill
/// shows the level (0...1). Double-click the readout to type a value. Holding
/// Option while dragging gives fine control.
private struct QuickMixScrubField: View {
    let label: LocalizedStringResource
    @Binding var value: Float
    let display: String
    var entry: ParameterValueEntry
    var showsFlashingWarning = false

    @State private var dragStart: Float?
    @State private var width: CGFloat = 200
    @State private var smoother = DragSmoother()

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 3) {
                Text(label)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if showsFlashingWarning {
                    FlashingLightIndicator()
                        .help("Can produce flashing or rapidly changing light.")
                }
            }
            Spacer(minLength: 4)
            ParameterValueField($value, in: 0...1, display: display, entry: entry)
                .fontWeight(.semibold)
                .monospacedDigit()
        }
        .font(.caption)
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(alignment: .leading) {
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.secondary.opacity(0.16))
                Rectangle()
                    .fill(Color.blue.opacity(dragStart == nil ? 0.32 : 0.45))
                    .frame(width: width * CGFloat(min(max(value, 0), 1)))
            }
        }
        // The drag maps the field's full width to the full range.
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = max($0, 1) }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .contentShape(RoundedRectangle(cornerRadius: 6))
        .gesture(
            DragGesture(minimumDistance: 2)
                .onChanged { drag in
                    // A drag begun while the last is still easing starts from where that one was heading.
                    let start = dragStart ?? smoother.target.map { Float($0) } ?? value
                    if dragStart == nil { dragStart = start }
                    var delta = Float(drag.translation.width / width)
                    #if os(macOS)
                    if NSEvent.modifierFlags.contains(.option) { delta *= 0.2 }
                    #endif
                    smoother.setTarget(Double(min(max(start + delta, 0), 1)), from: Double(value), span: 1) { eased in
                        let eased = Float(eased)
                        if eased != value { value = eased }
                    }
                }
                .onEnded { _ in
                    dragStart = nil
                    smoother.release {}
                }
        )
        .onDisappear { smoother.settle() }
        #if os(macOS)
        .onHover { inside in
            if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
        }
        #endif
        .help("Drag sideways to change. Double-click the value to type one.")
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label))
        .accessibilityValue(display)
        .accessibilityAdjustableAction { direction in
            smoother.settle()
            switch direction {
            case .increment: value = min(value + 0.05, 1)
            case .decrement: value = max(value - 0.05, 0)
            @unknown default: break
            }
        }
    }
}

/// A mixer-style dial: a 270° arc showing the level (0...1). Drag up or down
/// on it to change the value; double-tap the readout to type one.
private struct QuickMixDial: View {
    let label: LocalizedStringResource
    @Binding var value: Float
    let display: String
    var entry: ParameterValueEntry
    var showsFlashingWarning = false
    var size: CGFloat = DirectControlSize.mixDial

    @State private var dragStart: Float?
    @State private var smoother = DragSmoother()

    private let sweep: CGFloat = 0.75

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                Circle()
                    .trim(from: 0, to: sweep)
                    .stroke(Color.secondary.opacity(0.25), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                Circle()
                    .trim(from: 0, to: sweep * CGFloat(min(max(value, 0), 1)))
                    .stroke(Color.blue, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                ParameterValueField($value, in: 0...1, display: display, entry: entry)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .rotationEffect(.degrees(-135))
            }
            .rotationEffect(.degrees(135))
            .frame(width: size, height: size)
            .scaleEffect(dragStart == nil ? 1 : 1.06)
            .animation(.easeOut(duration: 0.12), value: dragStart == nil)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { drag in
                        let start = dragStart ?? smoother.target.map { Float($0) } ?? value
                        if dragStart == nil { dragStart = start }
                        // A 160-point vertical drag spans the whole range.
                        let goal = min(max(start - Float(drag.translation.height / 160), 0), 1)
                        smoother.setTarget(Double(goal), from: Double(value), span: 1) { eased in
                            let eased = Float(eased)
                            if eased != value { value = eased }
                        }
                    }
                    .onEnded { _ in
                        dragStart = nil
                        smoother.release {}
                    }
            )
            .onDisappear { smoother.settle() }

            HStack(spacing: 3) {
                Text(label)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if showsFlashingWarning {
                    FlashingLightIndicator()
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label))
        .accessibilityValue(display)
        .accessibilityAdjustableAction { direction in
            smoother.settle()
            switch direction {
            case .increment: value = min(value + 0.05, 1)
            case .decrement: value = max(value - 0.05, 0)
            @unknown default: break
            }
        }
    }
}
