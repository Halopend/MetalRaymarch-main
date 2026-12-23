import SwiftUI

extension ContentView {
    var infiniteZoomControls: some View {
        InfiniteZoomControls(cache: cache) { id in
            revealTransformID = id
            openQuickToggleRoute(.shape(.transformations))
        }
    }
}

/// The same scene controls are available from View → Motion and the
/// animation library. A repeat is part of the scene, independent of playback.
struct InfiniteZoomControls: View {
    let cache: ControlStateStore
    let openRepeat: (UUID) -> Void
    @AppStorage("View.scrollRepeatZoom") private var scrollsLoop = true

    var body: some View {
        let scene = cache.zoomControls
        VStack(alignment: .leading, spacing: 10) {
            if let op = scene.leadingRepeat {
                Toggle(isOn: enabled(in: scene)) {
                    Label("Infinite Zoom", systemImage: "infinity").font(.headline)
                }
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 4) {
                        if scene.editableRepeatID != nil {
                            Button {
                                if let id = cache.zoomRepeatToReveal(in: scene) { openRepeat(id) }
                            } label: {
                                Label(op.kind.displayName, systemImage: "arrow.up.forward")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("Open this repeat in Shape → Transform.")
                            .accessibilityHint("Open this repeat in Shape → Transform.")
                        } else {
                            Label(op.kind.displayName, systemImage: op.kind.icon)
                        }
                        if let seconds = scene.loopSeconds {
                            Text("\(seconds, specifier: "%.1f") s per loop")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 4)
                    // Always there while a repeat leads the stack, so Scale
                    // and Spiral can be swapped without opening Transform.
                    if cache.canUndoZoomSetup(in: scene) {
                        Button(cache.hasRecordedZoomSetup(in: scene) ? "Undo Setup" : "Change Repeat") {
                            cache.undoZoomSetup(in: scene)
                        }
                        .controlSize(.small)
                        .help("Take this repeat out and choose between Scale and Spiral again.")
                        .accessibilityHint("Takes this repeat out so you can choose between Scale and Spiral")
                    }
                }
                .font(.caption)
                Toggle(isOn: Binding(get: { scrollsLoop },
                                     set: { scrollsLoop = $0; cache.renderSettings?.scrollRepeatZoomEnabled = $0 })) {
                    #if os(macOS)
                    Text("Attach to scroll")
                    #else
                    Text("Attach to pinch")
                    #endif
                }
                .font(.caption)
                .help("Scrolling or pinching travels through the repeat without end, instead of moving the camera to its zoom limit.")
            } else {
                Label("Infinite Zoom", systemImage: "infinity").font(.headline)
                if !scene.playing {
                    setupOptions(scene)
                }
                if scene.leadingRepeat == nil {
                    Divider()
                    Toggle("Auto Camera Zoom", isOn: enabled(in: scene))
                }
            }
            if scene.playing {
                Text("Stop keyframe playback to adjust zoom.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if scene.leadingRepeat != nil || scene.motion.infiniteZoomEnabled {
                speedControls(scene)
            }
        }
        .disabled(scene.playing)
        .toggleStyle(.switch)
        .tint(.blue)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .onAppear { cache.refreshZoomControls() }
    }

    private func enabled(in scene: ZoomControlState) -> Binding<Bool> {
        Binding(get: { cache.zoomControls.motion.infiniteZoomEnabled },
                set: { cache.setZoomEnabled($0, in: scene) })
    }

    @ViewBuilder
    private func setupOptions(_ scene: ZoomControlState) -> some View {
        if scene.editableKinds?.isDisjoint(with: [SpaceWarpKind.scaleRepeat.rawValue,
                                                         SpaceWarpKind.spiralRepeat.rawValue]) == true {
            Text("Enable repeat editing in Shape → Transform to set up a loop.").font(.caption)
        } else if scene.setup(for: .scaleRepeat) == nil && scene.setup(for: .spiralRepeat) == nil {
            Text("Make room for a standalone repeat in Shape → Transform.").font(.caption)
        } else {
            Text("Choose a repeat to start looping. Scale zooms straight through the scene. Spiral adds a turn.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 138, maximum: 200), spacing: 8)], alignment: .leading, spacing: 8) {
                ForEach([SpaceWarpKind.scaleRepeat, .spiralRepeat]) { kind in
                    if let setup = scene.setup(for: kind) {
                        Button {
                            cache.startZoomLoop(kind, in: scene)
                        } label: {
                            Label(kind.displayName, systemImage: setup == .add ? "plus" : "arrow.up.to.line")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .help(setup == .add ? "Add this repeat at the front of the transform stack and start zooming." : "Enable the existing repeat, move it to the front, and start zooming.")
                        .accessibilityHint("Start infinite zoom with this repeat")
                    }
                }
            }
            if scene.hasReusableRepeat {
                Text("The up arrow moves an existing repeat to the front of the transform stack.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func speedControls(_ scene: ZoomControlState) -> some View {
        let rate = scene.motion.infiniteZoomRate
        return VStack(spacing: 8) {
            HStack {
                Text("Direction").font(.caption)
                Spacer()
                Picker("Zoom direction", selection: Binding(
                    get: { cache.zoomControls.motion.infiniteZoomRate >= 0 },
                    set: { inward in
                        let speed = rate == 0 ? SceneMotionState().infiniteZoomRate : abs(rate)
                        cache.setZoomRate(inward ? speed : -speed, in: scene)
                    }
                )) {
                    Text("In").tag(true)
                    Text("Out").tag(false)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 200)
            }
            HStack {
                #if !os(iOS)
                Text("Zoom speed").font(.caption)
                #endif
                ParameterSlider(value: Binding(
                    get: { abs(cache.zoomControls.motion.infiniteZoomRate) },
                    set: { cache.setZoomRate(rate < 0 ? -$0 : $0, in: scene) }
                ), in: 0.01...RenderSettings.infiniteZoomMaxRate, title: "Zoom speed",
                   display: String(format: "%.2f", locale: .current, abs(rate)), allowsRangeOverride: false)
                .accessibilityLabel("Zoom speed")
            }
        }
    }
}
