//
//  ContentView+SettingsTab.swift
//  Threshold
//
//  Settings tab UI extracted from ContentView.swift (Phase C refactor).
//  Stored properties remain on the main `ContentView` struct; only computed
//  views and helper methods live here.
//

import SwiftUI

/// Identifiable wrapper so the export share sheet is presented via
/// `sheet(item:)` — guarantees the URL exists when the sheet body builds.
struct ExportShareItem: Identifiable {
    let url: URL
    var id: URL { url }
}

extension ContentView {
    // ═══════════════════════════════════════════════════════════════════════════
    // MARK: - Settings Tab
    // ═══════════════════════════════════════════════════════════════════════════
    
    /// Settings tab — split into five inner sub-tabs (Display, Gestures,
    /// Sharing, Export, Advanced) for faster navigation. Driven by
    /// `@AppStorage("ContentView.settingsSubTab") settingsSubTab` on
    /// `ContentView` so the user's last selection persists across launches.
    var settingsTabContent: some View {
        VStack(spacing: 0) {
            // Segmented tab picker. Wrapped in a top bar with a small
            // "Show Welcome Again" affordance on the trailing edge so users
            // can replay the onboarding from settings.
            HStack(spacing: 12) {
                if usesPopoutControls {
                    // The side bar's second level picks the page.
                    Spacer()
                } else {
                    Picker("Settings section", selection: settingsSubTabBinding) {
                        ForEach(SettingsSubTab.visibleCases) { tab in
                            Label(tab.rawValue.localizedDisplay, systemImage: tab.icon).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .help("Choose a settings section")
                }

                Button {
                    #if os(iOS)
                    isWelcomePresented = true
                    #else
                    openWindow(id: AppModel.onboardingWindowID)
                    #endif
                } label: {
                    Label("Show Welcome", systemImage: AppIcons.questionmarkCircle)
                        .labelStyle(.iconOnly)
                        .font(.title3)
                }
                .buttonStyle(.borderless)
                .help("Replay the welcome and onboarding")
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 8)

            Divider()

            GeometryReader { geometry in
                let wide = geometry.size.width >= 688
                ScrollView(.vertical, showsIndicators: true) {
                    Group {
                        switch settingsSubTab {
                        case .display:   settingsDisplayContent(wide: wide)
                        case .gestures:  settingsDisplayContent(wide: wide)
                        case .sharing:   settingsSharingContent(wide: wide)
                        case .export:    settingsExportContent(wide: wide)
                        case .advanced:  settingsAdvancedContent(wide: wide)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
        }
    }

    @ViewBuilder
    private func settingsSections<Content: View>(
        wide: Bool, spacing: CGFloat, @ViewBuilder content: () -> Content
    ) -> some View {
        #if os(macOS)
        // Two 320-point columns, a 16-point gutter and 16-point page margins.
        // Masonry, not a row grid: a short card next to a tall one would
        // otherwise leave a hole the height of the difference.
        SettingsMasonryLayout(columns: wide ? 2 : 1, spacing: 16, rowSpacing: spacing) {
            content()
        }
        #else
        VStack(alignment: .leading, spacing: spacing, content: content)
        #endif
    }

    // MARK: - Shortcut pane

    /// A standalone pane (selected from the section rail) holding a flat,
    /// scannable page of master on/off switches for feature categories whose
    /// controls are otherwise scattered across the Effects, Shape, and Advanced
    /// tabs. Each switch binds to the same underlying enable flag the detailed
    /// control surfaces use, so flipping one here is identical to toggling it on
    /// its home tab — this is just one place to find them all.
    var quickTogglesTabContent: some View {
        let sections = quickToggleSections
        let candidates = quickToggleCandidates(sections)
        let saved = QuickToggleArrangement.shared.itemIDs
        return ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Label(AppRoute.quickToggles.title, systemImage: "switch.2")
                        .font(.headline)
                    Spacer(minLength: 8)
                    QuickToggleCustomizeButton(candidates: candidates)
                }
                Text("Tap a tile to flip a feature on or off. Lit tiles are on. Each tile is resolved from the same semantic control catalog as radial and spatial controls.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let saved {
                    // The user's own selection and order, as one grid.
                    let shown = QuickToggleArrangement.shown(saved: saved, offered: candidates.map(\.id))
                    if shown.isEmpty {
                        Text("No tiles shown. Use Customize to add some.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 10)], spacing: 10) {
                            ForEach(shown, id: \.self) { id in quickToggleItem(id) }
                        }
                    }
                } else {
                    if let animationManager = appModel.animationManager {
                        // Live session recording moved here from the bottom bar.
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Session").font(.headline)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 10)], spacing: 10) {
                                quickRecordSessionTile(animationManager)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                        quickToggleSection(section.name, descriptors: section.descriptors)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }

    /// Every tile on offer, in the default (grouped) order.
    private func quickToggleCandidates(
        _ sections: [(name: String, descriptors: [ToggleDescriptor])]
    ) -> [QuickToggleCandidate] {
        var items: [QuickToggleCandidate] = []
        if appModel.animationManager != nil {
            items.append(QuickToggleCandidate(
                id: QuickToggleArrangement.recordSessionID,
                name: String(localized: "Record Session"),
                icon: AppIcons.recordCircle
            ))
        }
        var seen = Set<String>()
        for section in sections {
            for descriptor in section.descriptors where seen.insert(descriptor.controlID.rawValue).inserted {
                items.append(QuickToggleCandidate(
                    id: descriptor.controlID.rawValue,
                    name: descriptor.name.localizedDisplay,
                    icon: descriptor.icon
                ))
            }
        }
        return items
    }

    @ViewBuilder
    private func quickToggleItem(_ id: String) -> some View {
        if id == QuickToggleArrangement.recordSessionID {
            if let animationManager = appModel.animationManager {
                quickRecordSessionTile(animationManager)
            }
        } else if case .toggle(let descriptor) = ParameterCatalog.semanticByID[ControlID(id)] {
            quickToggleTile(descriptor)
        }
    }

    private var quickToggleSections: [(name: String, descriptors: [ToggleDescriptor])] {
        let key = ControlCatalogProjectionKey(
            profile: appModel.platformProfile,
            route: nil,
            presentation: .quickToggles,
            fractalType: cache.fractalType,
            catalogRevision: ParameterCatalog.catalogRevision,
            transformRevision: cache.spaceWarpStructureRevision,
            featureFlags: 0
        )
        return appModel.controlProjectionCache.sections(for: key).compactMap { section in
            let descriptors = section.controlIDs.compactMap { id -> ToggleDescriptor? in
                guard case .toggle(let descriptor) = ParameterCatalog.semanticByID[id] else { return nil }
                return descriptor
            }
            return descriptors.isEmpty ? nil : (section.name, descriptors)
        }
    }

    private func quickToggleSection(
        _ title: String,
        descriptors: [ToggleDescriptor]
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.localizedDisplay).font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 10)], spacing: 10) {
                ForEach(descriptors) { descriptor in quickToggleTile(descriptor) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var quickToggleOnFill: LinearGradient {
        LinearGradient(
            colors: [.red, .orange, .yellow, .green, .blue, .purple],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    /// Starts / stops live session recording (saved as an animation scene).
    private func quickRecordSessionTile(_ animationManager: AnimationManager) -> some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            let on = animationManager.isRecording
            let available = !animationManager.isPlaying
            VStack(spacing: 6) {
                Image(systemName: on ? AppIcons.stopFill : AppIcons.recordCircle)
                    .font(.title3)
                    .symbolRenderingMode(.hierarchical)
                Text(on ? "Stop \(DisplayFormat.minutesSeconds(animationManager.recordingElapsed))" : "Record Session")
                    .font(.caption)
                    .fontWeight(.medium)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 72)
            .padding(8)
            .foregroundStyle(on ? Color.white : Color.secondary)
            .background {
                RoundedRectangle(cornerRadius: 14)
                    .fill(on ? AnyShapeStyle(Color.red) : AnyShapeStyle(Color.gray.opacity(0.16)))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(on ? Color.white.opacity(0.35) : Color.white.opacity(0.08), lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 14))
            .opacity(available ? 1 : 0.3)
            .onTapGesture { animationManager.toggleRecording() }
            .disabled(!available)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Record Session")
            .accessibilityValue(on ? "Recording" : "Off")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { animationManager.toggleRecording() }
            .help(on ? "Stop live session recording" : "Record the live session as an animation scene")
        }
    }

    private func quickToggleTile(_ descriptor: ToggleDescriptor) -> some View {
        let access = appModel.controlAccessService
        let available = descriptor.isAvailable(cache)
        let on = access.readToggle(descriptor.controlID) ?? false
        let home = descriptor.placement.route
        let tile = VStack(spacing: 6) {
            Image(systemName: descriptor.icon)
                .font(.title3)
                .symbolRenderingMode(.hierarchical)
            Text(descriptor.name.localizedDisplay)
                .font(.caption)
                .fontWeight(.medium)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, minHeight: 72)
        .padding(8)
        .foregroundStyle(on ? Color.white : Color.secondary)
        .background {
            RoundedRectangle(cornerRadius: 14)
                .fill(on ? AnyShapeStyle(quickToggleOnFill) : AnyShapeStyle(Color.gray.opacity(0.16)))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(on ? Color.white.opacity(0.35) : Color.white.opacity(0.08), lineWidth: 1)
        }
        .overlay(alignment: .topTrailing) {
            if home != nil {
                Image(systemName: "arrow.up.forward")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(on ? Color.white.opacity(0.7) : Color.secondary.opacity(0.5))
                    .padding(6)
            }
        }
        .shadow(color: on ? .black.opacity(0.18) : .clear, radius: 4, y: 2)
        .contentShape(RoundedRectangle(cornerRadius: 14))
        .opacity(available ? 1 : 0.3)
        .animation(.easeInOut(duration: 0.18), value: on)
        .onLongPressGesture(minimumDuration: 0.4) {
            if let home { openQuickToggleRoute(home) }
        }
        .onTapGesture {
            access.writeToggle(!on, to: descriptor.controlID)
        }
        .disabled(!available)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(descriptor.name.localizedDisplay)
        .accessibilityValue(on ? "On" : "Off")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { access.writeToggle(!on, to: descriptor.controlID) }
        .help(home != nil ? String(localized: "\(descriptor.name.localizedDisplay) — long-press to open its controls") : descriptor.name.localizedDisplay)

        if let home {
            return AnyView(tile.accessibilityAction(named: Text("Open controls")) {
                openQuickToggleRoute(home)
            })
        }
        return AnyView(tile)
    }

    // MARK: - Display sub-view

    /// Display-focused settings: Platform (visionOS), handedness, lighting,
    /// HUD toggles, and resolution. Extracted from the old "General" tab
    /// so the user has one place to find visual / display-related knobs.
    private func settingsDisplayContent(wide: Bool) -> some View {
        settingsSections(wide: wide, spacing: 12) {
            // Platform — only relevant on visionOS. On iOS/macOS the
            // immersive floor field is never rendered, so the section is
            // hidden entirely.
#if os(visionOS)
            platformSection
#endif

            ControlPanelBackgroundSection()
            handednessSection
            sceneListSection

            // Text size — Dynamic Type for the menu. visionOS only: Mac/iPad
            // already honor the system text-size setting, so an in-app knob would
            // be redundant there.
#if os(visionOS)
            textSizeSection
            sliderWindowFadeSection
            frameRateReadoutSection
#endif

#if os(iOS) || os(macOS)
            radialMenuBetaSection
#endif

#if os(macOS)
            macLauncherSection
            sceneNavigationFeedbackSection
            macPerformanceDisplaySection
#endif
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

#if !os(visionOS)
    /// Opt-in that unhides Vision Pro Mixed-reality scenes on flat-display
    /// hosts (`MixedRealitySceneCatalogSettings`). The toggle updates the
    /// scene catalog, the Mixed browse section, navigation, and the cue
    /// scene switcher live.
    private var mixedRealityScenesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $includesMixedRealityScenes) {
                VStack(alignment: .leading, spacing: 2) {
                    Label("Vision Pro Mixed Scenes", systemImage: "circle.dashed.inset.filled")
                        .font(.headline)
                    Text("Shows mixed-reality scenes in the scene library and the Mixed browse section. They are authored to composite over the room passthrough on Vision Pro; here they render as ordinary scenes.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(.mint)
            // The catalog filters live, but the animation-scene list is
            // rebuilt on scene-input changes — nudge it so animation library
            // entries follow the toggle in the same moment.
            .onChange(of: includesMixedRealityScenes) {
                appModel.animationManager?.refreshSceneVisibility()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsCard()
    }
#endif

    /// Card size in the Explore scene list.
    private var sceneListSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Scene List", systemImage: "rectangle.grid.1x2")
                .font(.headline)
            Picker("Scene list layout", selection: $sceneListDensity) {
                Text("Compact").tag(SceneListDensity.compact)
                Text("Expanded").tag(SceneListDensity.expanded)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Text("Compact fits more scenes on screen in Explore. Expanded gives each scene a taller card.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsCard()
    }

    private var radialMenuBetaSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $radialMenuEnabled) {
                HStack(spacing: 8) {
                    Label("Radial Menu", systemImage: NavigationPresentationStyle.radial.systemImage)
                        .font(.headline)
                    Text("BETA")
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .tracking(0.5)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.orange.opacity(0.18), in: Capsule())
                        .foregroundStyle(.orange)
                }
            }
            Text("Enables the radial navigation menu. This beta feature is off until you turn it on.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsCard()
    }

#if os(macOS)
    private var sceneNavigationFeedbackSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $showSceneNavigationFeedback) {
                VStack(alignment: .leading, spacing: 2) {
                    Label("Scene Switcher Panel", systemImage: "rectangle.stack.badge.play")
                        .font(.headline)
                    Text("Shows the current scene with previous and next controls after you switch scenes.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(.orange)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsCard()
    }

    private var macPerformanceDisplaySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Performance Display", systemImage: AppIcons.chartBarFill)
                .font(.headline)

            Toggle("Show FPS indicator in viewport", isOn: $showFPSInHUD)
            Text("Shows FPS, GPU time, render path, and shader status in the top-left corner.")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Toggle("Show p95, p99, and hitch count", isOn: $showFrameGapsInHUD)
                .disabled(!showFPSInHUD)
                .padding(.leading, 16)

            Divider()

            Toggle("Show metrics in bottom menu", isOn: $showPerformanceInMenu)
            Text("Adds compact FPS, GPU frame time, and render quality to the bottom menu bar.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsCard()
    }

    private var macLauncherSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Menu Navigation", systemImage: macTabLauncherStyle.systemImage)
                .font(.headline)

            Picker("Navigation style", selection: $macTabLauncherStyle) {
                ForEach(NavigationPresentationStyle.allCases.filter { $0 != .radial || radialMenuEnabled }, id: \.self) { style in
                    Label(style.displayName, systemImage: style.systemImage).tag(style)
                }
            }
            .pickerStyle(.segmented)

            Text(macTabLauncherStyle.explanation)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsCard()
    }

#endif

#if os(visionOS)
    private var sliderWindowFadeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Fade Window While Adjusting Sliders", isOn: Binding(
                get: { VisionSliderFocusSwitch.shared.enabled },
                set: { VisionSliderFocusSwitch.shared.enabled = $0 }
            ))
                .font(.headline)
            Text("Hides the surrounding window and navigation while you adjust a slider, keeping the active slider visible. The window returns when you release it. Also available in the \(AppRoute.quickToggles.title) tab.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsCard()
    }

    private var frameRateReadoutSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Performance Display", systemImage: AppIcons.chartBarFill)
                .font(.headline)
            Toggle("Show Frame Rate in the Scene", isOn: Binding(
                get: { FrameRateReadoutSwitch.shared.enabled },
                set: { FrameRateReadoutSwitch.shared.enabled = $0 }
            ))
            Text("Keeps the frame rate and GPU time in front of you while a scene is drawing, even with this window closed. Also available in the \(AppRoute.quickToggles.title) tab.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsCard()
    }

    /// Canonical home for the visionOS glass-floor platform controls.
    private var platformSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Platform", systemImage: AppIcons.circleHexagongridFill)
                    .font(.headline)
                Spacer()
                if cache.display.platformEnabled {
                    Text(LocaleFormat.length(meters: Double(cache.display.platformRadius)))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Toggle("Show Platform", isOn: Binding(
                    get: { cache.display.platformEnabled },
                    set: { cache.setPlatformEnabled($0) }
                ))
                .labelsHidden()
                .tint(.cyan)
            }

            Text("Renders a glass floor in the immersive space. The fractal color blends through it so the platform reads as a thick transparent surface. Disable for a clean floor-less view.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)

            if cache.display.platformEnabled {
                CatalogSliderRow(spec: ControlCatalog.platformRadius, cache: cache, label: "Radius", icon: "circle.dotted")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsCard()
    }
#endif

    /// iOS-only toggle for the fingertip glow indicators drawn over the
    /// render view (cyan = orbit, violet = pan/zoom).
#if os(iOS)
    private var touchIndicatorsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $showTouchIndicators) {
                VStack(alignment: .leading, spacing: 2) {
                    Label("Touch Indicators", systemImage: AppIcons.handTapFill)
                        .font(.headline)
                    Text("Shows a glowing dot under each finger on the fractal view, tinted by gesture: cyan while orbiting, violet while panning or zooming.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(.cyan)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsCard()
    }
#endif

    /// Which physical edge the controls use, stored as `leftHandedMode`.
    /// On Vision Pro it is also the hand that opens the spatial menu, so it is
    /// asked as a dominant hand there. On iPhone, iPhone Duo, iPad and Mac it
    /// only places the control rail and panel, the movement pad and the
    /// rotation sphere, in every orientation, so it is asked as a side.
    private var handednessSection: some View {
        let handedBinding = Binding<Bool>(
            get: { appModel.renderSettings.leftHandedMode },
            set: { appModel.renderSettings.leftHandedMode = $0 }
        )
        return VStack(alignment: .leading, spacing: 8) {
#if os(visionOS)
            Label("Handedness", systemImage: AppIcons.handPointUpLeftFill)
                .font(.headline)
            Picker("Dominant hand", selection: handedBinding) {
                Label("Right", systemImage: AppIcons.handRaisedFingersSpreadFill).tag(false)
                Label("Left",  systemImage: AppIcons.handRaisedFingersSpread).tag(true)
            }
            .pickerStyle(.segmented)
            Text("The movement pad and rotation sphere appear on this side in View.")
                .font(.caption2)
                .foregroundStyle(.secondary)
#else
            Label("Control Alignment", systemImage: "rectangle.split.2x1")
                .font(.headline)
            Picker("Align controls to", selection: handedBinding) {
                Label("Left", systemImage: "sidebar.left").tag(true)
                Label("Right", systemImage: "sidebar.right").tag(false)
            }
            .pickerStyle(.segmented)
            Text("The controls, movement pad and rotation sphere sit on this side of the screen in every orientation.")
                .font(.caption2)
                .foregroundStyle(.secondary)
#endif
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsCard()
    }

    /// Menu text size (visionOS). Enlarges the menu's text via Dynamic Type so it
    /// stays crisp and reflows — icons and chrome geometry are left alone. Backed
    /// by `@AppStorage(DS.textSizeStorageKey)` on `ContentView` and applied on the
    /// menu body via `.dynamicTypeSize`, so text resizes live as the slider moves.
#if os(visionOS)
    private var textSizeSection: some View {
        // Discrete slider over DS.textSizeSteps via a Double proxy binding.
        let stepBinding = Binding<Double>(
            get: { Double(uiMenuTextSizeIndex) },
            set: { uiMenuTextSizeIndex = Int($0.rounded()) }
        )
        let lastIndex = DS.textSizeSteps.count - 1
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Text Size", systemImage: "textformat.size")
                    .font(.headline)
                Spacer()
                Text(DS.textSizeLabel(forIndex: uiMenuTextSizeIndex))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ParameterSlider(value: stepBinding, in: 0...Double(lastIndex), step: 1,
                            showsValue: false, allowsRangeOverride: false)
                .tint(.indigo)

            HStack {
                Text("Enlarges the menu's text while keeping it sharp; the panels reflow to fit. Icons and buttons are left at their normal size.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Reset") { uiMenuTextSizeIndex = DS.defaultTextSizeIndex }
                    .buttonStyle(.borderless)
                    .font(.caption.weight(.semibold))
                    .disabled(uiMenuTextSizeIndex == DS.defaultTextSizeIndex)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsCard()
    }
#endif

    // MARK: - Gestures sub-view

    // MARK: - Sharing sub-view

    /// Sharing sub-view: anonymous aggregate analytics and iCloud Drive.
    private func settingsSharingContent(wide: Bool) -> some View {
        settingsSections(wide: wide, spacing: 12) {
            storageLocationSection
            communitySharingSection
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // ─────────────────────────────────────────────────────────────────
    // MARK: Storage Location (On This Device / iCloud Drive)
    // ─────────────────────────────────────────────────────────────────

    @ViewBuilder
    private var storageLocationSection: some View {
        let mode = StorageLocation.shared.mode
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Storage Location", systemImage: AppIcons.folder).font(.headline)
                Spacer()
                if mode == .iCloud && !StorageLocation.shared.isICloudAvailable {
                    ProgressView().controlSize(.small)
                }
            }

            Text("Where your scenes, animations, and presets live. Pick **iCloud Drive** to browse them in Files and sync across your devices; **On This Device** keeps them private to this device. A local safety backup is always kept either way, and switching merges both stores so nothing is lost.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Picker("Storage", selection: Binding(
                get: { StorageLocation.shared.mode },
                set: { newMode in appModel.switchStorageMode(to: newMode) }
            )) {
                ForEach(StorageMode.allCases, id: \.self) { m in
                    Label(m.displayName, systemImage: m.iconName).tag(m)
                }
            }
            .pickerStyle(.segmented)

            if mode == .iCloud {
                if StorageLocation.shared.isICloudAvailable {
                    Text("Browse in Files → iCloud Drive → **Threshold**.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                } else {
                    Text("iCloud Drive isn't available yet — sign in to iCloud in System Settings. Your data stays on this device until it resolves.")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsCard()
    }

    private var communitySharingSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Help Improve Threshold", systemImage: AppIcons.person3Fill)
                    .font(.headline)
                Spacer()
                Image(systemName: UsageAnalytics.shared.analyticsEnabled
                      ? "checkmark.circle.fill"
                      : "minus.circle")
                    .foregroundStyle(UsageAnalytics.shared.analyticsEnabled ? .green : .secondary)
                    .help(UsageAnalytics.shared.analyticsEnabled
                          ? "Anonymous analytics are on"
                          : "Anonymous analytics are off")
            }

            Text("Optionally share anonymous feature, quality, and performance totals, plus your ratings of built-in scenes. Sharing stays off until you enable it.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Toggle(isOn: Binding(
                get: { UsageAnalytics.shared.analyticsEnabled },
                set: { UsageAnalytics.shared.analyticsEnabled = $0 }
            )) {
                Label(
                    UsageAnalytics.shared.analyticsEnabled ? "Share anonymous analytics" : "Anonymous analytics are off",
                    systemImage: UsageAnalytics.shared.analyticsEnabled ? AppIcons.person3Fill : AppIcons.personSlash
                )
            }
            .tint(.blue)

            VStack(alignment: .leading, spacing: 6) {
                Label("What is shared:", systemImage: AppIcons.checkmarkCircle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text("• Aggregate feature use, render quality, and performance\n• Star ratings you give built-in scenes, with the date\n• App, operating-system, and device model\n• Never your user name, preset names, files, scene position, or custom distance estimator")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            // Only for someone who opted in before ratings were included.
            if UsageAnalytics.shared.analyticsEnabled, !UsageAnalytics.shared.sharesRatings {
                Text("Scene ratings are now part of anonymous analytics. Yours stay private until you turn sharing off and on again.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Link("Privacy Policy", destination: URL(string: "https://github.com/Halopend/MetalRaymarch-main/blob/main/PRIVACY_POLICY.md")!)
                .font(.caption)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsCard()
    }

    // (Old `settingsGeneralContent` removed — the settings tab now
    // dispatches to `settingsDisplayContent` / `settingsGesturesContent`
    // / `settingsSharingContent` / `settingsExportContent` /
    // `settingsAdvancedContent` based on the segmented sub-tab picker.)

    private var themeColor: Color {
        // Derive theme color from the current gradient preset
        switch cache.color.gradientState.gradientPreset {
        case .classic:    return Color(red: 0.8, green: 0.5, blue: 0.2)
        case .ocean:      return Color(red: 0.1, green: 0.5, blue: 0.9)
        case .fire:       return Color(red: 1.0, green: 0.4, blue: 0.1)
        case .forest:     return Color(red: 0.2, green: 0.7, blue: 0.3)
        case .nebula:     return Color(red: 0.6, green: 0.3, blue: 0.9)
        case .mono:       return Color(red: 0.5, green: 0.5, blue: 0.55)
        case .aurora:     return Color(red: 0.2, green: 0.9, blue: 0.6)
        case .volcanic:   return Color(red: 0.9, green: 0.3, blue: 0.1)
        case .neonCyber:  return Color(red: 1.0, green: 0.2, blue: 0.8)
        case .neonSunset: return Color(red: 1.0, green: 0.5, blue: 0.3)
        case .neonMatrix: return Color(red: 0.0, green: 1.0, blue: 0.4)
        case .rainbow:    return Color(red: 0.9, green: 0.4, blue: 0.5)
        case .infrared:   return Color(red: 0.8, green: 0.2, blue: 0.2)
        case .twilight:   return Color(red: 0.5, green: 0.3, blue: 0.7)
        case .none:       return Color(red: 0.6, green: 0.3, blue: 0.9)  // default nebula
        }
    }


    
    // MARK: - Export & Share Tab

    private func settingsExportContent(wide: Bool) -> some View {
        settingsSections(wide: wide, spacing: 12) {
            // ── Current Preset Export ────────────────────────────────────
            VStack(spacing: 8) {
                HStack {
                    Label("Current Preset", systemImage: AppIcons.squareAndArrowUp)
                        .font(.headline)
                    Spacer()
                }
                Text("Export the current render settings as a shareable preset file.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 10) {
                    Button {
                        // Settled, so music/gesture modulation isn't baked in as authored.
                        let preset = FractalPreset.fromState(
                            appModel.parameterPipeline.settledSceneState(in: appModel.renderSettings),
                            name: "Export",
                            embeddedFormula: appModel.activeEmbeddedFormula
                        )
                        appModel.exportSceneFile(preset, asShown: true) { url in
                            exportShareItem = ExportShareItem(url: url)
                        }
                    } label: {
                        Label("Export Scene (.threshx)", systemImage: AppIcons.docBadgeArrowUp)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(themeColor)
                }
                Text("An exported scene carries its formula and effects, so it opens anywhere. Scenes in your library that use only your library and the app are saved as smaller .thresh files.")
                    .font(.caption2).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                let hasMusicMappings = !(appModel.renderSettings.musicReactiveMappings.isEmpty)
                if hasMusicMappings {
                    Button {
                        // Settled, so music/gesture modulation isn't baked in as authored.
                        var preset = FractalPreset.fromState(
                            appModel.parameterPipeline.settledSceneState(in: appModel.renderSettings),
                            name: "Music Export",
                            embeddedFormula: appModel.activeEmbeddedFormula
                        )
                        preset.musicReactiveMappings = appModel.renderSettings.musicReactiveMappings
                        let musicPreset = preset
                        appModel.exportSceneFile(musicPreset, asShown: true) { url in
                            exportShareItem = ExportShareItem(url: url)
                        }
                    } label: {
                        Label("Export Music-Reactive Scene (.threshx)", systemImage: AppIcons.musicNoteList)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.purple)
                }
            }
            .settingsCard()

            // ── Saved Presets Export ─────────────────────────────────────
            VStack(spacing: 8) {
                HStack {
                    Label("Saved Presets", systemImage: AppIcons.squareStack3dUp)
                        .font(.headline)
                    Spacer()
                }
                Text("Export saved scenes. Audio mappings stay inside the scene file.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if appModel.presetManager.presets.isEmpty {
                    Text("No saved presets.")
                        .foregroundStyle(.tertiary)
                        .font(.subheadline)
                        .padding(.vertical, 4)
                } else {
                    ForEach(appModel.presetManager.presets) { preset in
                        let hasMusic = !(preset.musicReactiveMappings?.isEmpty ?? true)
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(preset.name).font(.subheadline.weight(.medium))
                                HStack(spacing: 6) {
                                    // Every export is self-contained.
                                    Text(verbatim: ".\(ThresholdExportFormat.embeddedSceneExt)")
                                    if hasMusic {
                                        Label("Music", systemImage: AppIcons.musicNote)
                                    }
                                    if preset.embeddedFormula != nil {
                                        Label("Formula", systemImage: AppIcons.function)
                                    }
                                    if canOpenScenesFromExport, !appModel.presetManager.isAvailableOnVisionPro(preset) {
                                        unmarkedSceneLabel
                                    }
                                }
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if canOpenScenesFromExport {
                                Button("Open") {
                                    if appModel.openLibraryScene(preset) { finishOpeningSceneFromExport() }
                                }
                                .buttonStyle(.bordered)
                                .accessibilityLabel(Text("Open \(preset.name)"))
                            }
                            Button {
                                appModel.exportSceneFile(preset) { url in
                                    exportShareItem = ExportShareItem(url: url)
                                }
                            } label: {
                                Image(systemName: AppIcons.squareAndArrowUp)
                            }
                            .buttonStyle(.bordered)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            .settingsCard()

            // ── Custom Formula Export ────────────────────────────────────
            if let formula = appModel.activeEmbeddedFormula {
                VStack(spacing: 8) {
                    HStack {
                        Label("Custom Formula", systemImage: AppIcons.function)
                            .font(.headline)
                        Spacer()
                    }
                    Text("Export the active custom formula as a standalone shader file.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(formula.name).font(.subheadline.weight(.medium))
                            if let author = formula.author, !author.isEmpty {
                                Text("by \(author)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button {
                            let container = EmbeddedFormulaContainer(formula: formula)
                            exportOffMain({ container.exportToFile() }) { url in
                                exportShareItem = ExportShareItem(url: url)
                            }
                        } label: {
                            Label("Export Formula (.threshfx)", systemImage: AppIcons.docBadgeArrowUp)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                    }
                }
                .settingsCard()
            }

            // ── Animation Scene Export ───────────────────────────────────
            VStack(spacing: 8) {
                HStack {
                    Label("Animation Scenes", systemImage: AppIcons.filmStack)
                        .font(.headline)
                    Spacer()
                }
                Text("Export animation scenes. Scenes with attached songs export as music videos.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if let mgr = appModel.animationManager {
                    let scenes = canOpenScenesFromExport ? mgr.unfilteredScenes : mgr.scenes
                    if scenes.isEmpty {
                        Text("No scenes available.")
                            .foregroundStyle(.tertiary)
                            .font(.subheadline)
                            .padding(.vertical, 4)
                    } else {
                        ForEach(scenes) { scene in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(scene.name).font(.subheadline.weight(.medium))
                                    HStack(spacing: 6) {
                                        Text("\(scene.keyframes.count) keyframes")
                                        if scene.attachedSong != nil {
                                            Label("Music", systemImage: AppIcons.musicNote)
                                        }
                                        if canOpenScenesFromExport, !mgr.isAvailableOnVisionPro(scene) {
                                            unmarkedSceneLabel
                                        }
                                    }
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if canOpenScenesFromExport {
                                    Button("Open") { openAnimationFromExport(scene, using: mgr) }
                                        .buttonStyle(.bordered)
                                        .accessibilityLabel(Text("Open \(scene.name)"))
                                }
                                Button {
                                    exportOffMain({ AnimationManager.exportSceneFile(scene) }) { url in
                                        exportShareItem = ExportShareItem(url: url)
                                    }
                                } label: {
                                    Image(systemName: AppIcons.squareAndArrowUp)
                                }
                                .buttonStyle(.bordered)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                } else {
                    Text("Animation manager not available.")
                        .foregroundStyle(.tertiary)
                        .font(.subheadline)
                }
            }
            .settingsCard()

            // ── File Format Reference ───────────────────────────────────
            VStack(spacing: 8) {
                HStack {
                    Label("File Formats", systemImage: AppIcons.docText)
                        .font(.headline)
                    Spacer()
                }
                VStack(alignment: .leading, spacing: 4) {
                    // Single source of truth shared with the export writers.
                    ForEach(ThresholdExportFormat.allCases, id: \.ext) { format in
                        formatRow(ext: ".\(format.ext)", desc: format.summary)
                        if format == .scenePreset {
                            formatRow(ext: ".\(ThresholdExportFormat.embeddedSceneExt)",
                                      desc: String(localized: "Self-contained scene (formula and effects included)"))
                        }
                    }
                }
            }
            .settingsCard()
        }
        .sheet(item: $exportShareItem) { item in
            // Use the same native share UI as the Presets library so the two
            // export paths behave identically. UIActivityViewController /
            // NSSharingServicePicker dismiss themselves once the user picks a
            // destination or cancels — the previous custom ShareLink sheet had
            // no dismiss control and could get stuck on visionOS/macOS.
            ShareSheet(activityItems: [item.url])
        }
        #if os(macOS)
        // NSSharingServicePicker presents as a child window, pulling the
        // pointer off the sidebar's hover region — hold the panel open while
        // it's up, same as the other Mac sheets/popovers.
        .onChange(of: exportShareItem != nil) { _, isPresented in
            updateMacSheetMenuAdjustment(isPresented, holding: &isHoldingExportSheetAdjustment)
        }
        #endif
    }

    /// Settings → Advanced offers this only on Vision Pro, the one host whose
    /// library leaves scenes out for want of a mark.
    private var canOpenScenesFromExport: Bool {
        #if os(visionOS)
        opensScenesFromExport
        #else
        false
        #endif
    }

    private var unmarkedSceneLabel: some View {
        Label("Not marked for Vision Pro", systemImage: "exclamationmark.triangle")
            .foregroundStyle(.orange)
    }

    private func finishOpeningSceneFromExport() {
        #if os(visionOS)
        if appModel.immersiveSpaceState != .open { appModel.requestOpenImmersiveSpace() }
        #endif
        appModel.dismissMenuWindowForSceneLoad()
    }

    private func openAnimationFromExport(_ scene: AnimationScene, using manager: AnimationManager) {
        manager.currentScene = scene
        finishOpeningSceneFromExport()
        if scene.keyframes.count == 1 {
            manager.jumpToKeyframe(0)
        } else if scene.keyframes.count >= 2 {
            manager.play()
        }
    }

    private func formatRow(ext: String, desc: String) -> some View {
        HStack(spacing: 8) {
            Text(ext)
                .font(.caption.monospaced().weight(.semibold))
                .foregroundStyle(themeColor)
                .frame(width: 110, alignment: .leading)
            Text(desc)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
    }

    private func settingsAdvancedContent(wide: Bool) -> some View {
        @Bindable var appModel = appModel
        return settingsSections(wide: wide, spacing: 16) {
            // Touch indicators — only meaningful where fingers touch the
            // render view directly.
#if os(iOS)
            touchIndicatorsSection
#endif

            // Mixed-reality scenes are authored for Vision Pro Mixed
            // immersion. visionOS composites them over passthrough, so the
            // opt-in is only meaningful on flat-display hosts.
#if !os(visionOS)
            mixedRealityScenesSection
#else
            VStack(alignment: .leading, spacing: 8) {
                Toggle(isOn: $opensScenesFromExport) {
                    VStack(alignment: .leading, spacing: 2) {
                        Label("Open Scenes from Export", systemImage: "testtube.2")
                            .font(.headline)
                        Text("For testing. Settings > Export lists every scene with an Open button, including scenes not marked as available on Vision Pro. Those may run slowly or look wrong. The scene library does not change.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .settingsCard()
#endif

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Hidden Built-in Scenes", systemImage: "eye.slash")
                        .font(.headline)
                    Spacer()
                    if !appModel.presetManager.hiddenBundledPresets.isEmpty {
                        Button("Restore All") {
                            appModel.presetManager.restoreAllBundledPresets()
                        }
                        .buttonStyle(.bordered)
                    }
                }
                Text("Hidden scenes are removed from the scene library on this device. Restore any scene here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if appModel.presetManager.hiddenBundledPresets.isEmpty {
                    Text("No hidden built-in scenes.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(appModel.presetManager.hiddenBundledPresets) { preset in
                        HStack {
                            Text(preset.name).lineLimit(1)
                            Spacer()
                            Button("Restore") {
                                appModel.presetManager.restoreBundledPreset(id: preset.id)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .settingsCard()

            // Raymarcher acceleration controls were removed from here: they
            // duplicated Detail → Advanced through a second binding
            // mechanism (direct RenderSettings writes that bypassed the UI
            // cache), so the two surfaces could disagree. Detail →
            // Advanced is the single home for march knobs.

            VStack(alignment: .leading, spacing: 8) {
                RenderDiagnosticsView()
                Text("Live from the renderer. 'Drawable' is the actual per-eye render-target size the compositor granted — at 100% render quality it should reach the panel's native resolution. Render quality tracks the resolution slider.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .settingsCard()

            // ── Performance Sweep (per-build Vision Pro perf log) ──
            VStack(alignment: .leading, spacing: 8) {
                HStack { Image(systemName: AppIcons.timer).foregroundStyle(themeColor); Text("Performance Sweep").font(.headline) }
                let runner = appModel.perfSweepRunner
                Picker("Measurement", selection: Binding(get: { runner.measurementMode },
                                                         set: { runner.measurementMode = $0 })) {
                    ForEach(PerfMeasurementMode.allCases, id: \.self) { mode in
                        Text(mode.label).tag(mode)
                    }
                }.pickerStyle(.segmented).disabled(runner.isRunning)
                Text("Frame timing measures normal rendering. March steps counts raymarch work and adds measurement overhead.")
                    .font(.caption2).foregroundStyle(.secondary)
                Button {
                    if runner.isRunning { runner.cancel() }
                    else { runner.start(appModel: appModel) }
                } label: {
                    HStack {
                        Image(systemName: runner.isRunning ? AppIcons.stopCircleFill : AppIcons.playCircleFill)
                        Text(runner.isRunning ? "Cancel Sweep" : "Run Benchmark Sweep")
                    }
                }.buttonStyle(.borderedProminent).tint(runner.isRunning ? .red : themeColor)

                if runner.isRunning, runner.totalScenes > 0 {
                    ProgressView(value: Double(runner.currentScene), total: Double(runner.totalScenes))
                        .tint(themeColor)
                }
                Text(runner.progressText)
                    .font(.caption2).foregroundStyle(.secondary)
                Text("Loads a curated set of scenes, measures GPU/CPU/FPS on this device, and appends one record to Documents/PerfLog/perf-log.jsonl (+ perf-log.md). Run it with the immersive view up. Pull the files via the Files app and append them to the repo's PERF_LOG.jsonl to track performance across builds.")
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .settingsCard()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Settings card chrome and layout

extension View {
    /// Shared chrome for a top-level Settings section, so every card on every
    /// Settings page has the same padding, corner radius and fill.
    func settingsCard() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }
}

/// Masonry columns: each section, in order, goes into the column that is
/// currently shortest, so cards stack tightly with no row-height gaps.
struct SettingsMasonryLayout: Layout {
    var columns: Int
    var spacing: CGFloat
    var rowSpacing: CGFloat

    /// Placement memoized per container width. sizeThatFits and placeSubviews
    /// both need the same placement, and each one measures every card; without
    /// this the cards are measured at least twice per layout pass. SwiftUI calls
    /// updateCache whenever this layout's properties or any subview changes, so
    /// a card that grows or shrinks (a picker revealing rows) clears it.
    struct Cache {
        var width: CGFloat?
        var placement: (origins: [CGPoint], heights: [CGFloat]) = ([], [])
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache = Cache()
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.width ?? 640
        let heights = placement(subviews, width: width, cache: &cache).heights
        return CGSize(width: width, height: heights.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let columnWidth = self.columnWidth(for: bounds.width)
        for (index, origin) in placement(subviews, width: bounds.width, cache: &cache).origins.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y),
                                  proposal: ProposedViewSize(width: columnWidth, height: nil))
        }
    }

    private func columnWidth(for width: CGFloat) -> CGFloat {
        let count = CGFloat(max(columns, 1))
        return max((width - spacing * (count - 1)) / count, 0)
    }

    private func placement(
        _ subviews: Subviews, width: CGFloat, cache: inout Cache
    ) -> (origins: [CGPoint], heights: [CGFloat]) {
        if cache.width == width { return cache.placement }
        let result = place(subviews, width: width)
        cache.width = width
        cache.placement = result
        return result
    }

    private func place(_ subviews: Subviews, width: CGFloat) -> (origins: [CGPoint], heights: [CGFloat]) {
        let count = max(columns, 1)
        let columnWidth = self.columnWidth(for: width)
        var heights = Array(repeating: CGFloat(0), count: count)
        var origins: [CGPoint] = []
        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: columnWidth, height: nil))
            let column = heights.indices.min { heights[$0] < heights[$1] } ?? 0
            let y = heights[column] == 0 ? 0 : heights[column] + rowSpacing
            origins.append(CGPoint(x: CGFloat(column) * (columnWidth + spacing), y: y))
            heights[column] = y + size.height
        }
        return (origins, heights)
    }
}
