//
//  ContentViewComponents.swift
//  MetalProject
//
//  Self-contained helper views used by ContentView. Extracted from
//  ContentView.swift during the Phase 3 architecture refactor to reduce the
//  size of the main view file. These types take plain values/closures and do
//  not reference ContentView internals.
//

import SwiftUI

/// A plain Reset button that restores the current fractal to its saved settings.
struct ResetControl: View {
    let onReset: () -> Void

    var body: some View {
        Button(action: onReset) {
            HStack(spacing: 6) {
                Image(systemName: AppIcons.arrowCounterclockwise)
                    .font(.system(size: IconSize.small, weight: .semibold))
                Text("Reset")
                    .font(.subheadline.weight(.semibold))
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .background(Capsule().fill(Color.secondary.opacity(0.10)))
        .overlay(Capsule().stroke(Color.secondary.opacity(0.35), lineWidth: 1))
        .help("Reset the current fractal to its saved settings.")
    }
}

struct ExternalFileImportSheet: View {
    @Environment(AppModel.self) private var appModel
    let request: ExternalFileImportRequest
    let onPreview: () -> Void
    let onImport: () -> Void
    let onCancel: () -> Void

    // Label / colour / icon all derive from the imported file's format, resolved
    // once through ThresholdExportFormat (the single file-type registry) instead
    // of hand-checking the extension string in three places.
    private var format: ThresholdExportFormat? {
        ThresholdExportFormat(fileExtension: request.fileExtension)
    }

    /// A `.threshfx` is labelled by what it is (Surface Effect, Filter…), not
    /// by its file format.
    private var fileKind: String {
        effect?.effectKind.displayName ?? format?.displayName ?? String(localized: "Threshold File")
    }
    private var effect: EmbeddedFormula? { request.importedEffect }
    private var failureMessage: String? {
        appModel.externalImportFailure.flatMap { $0.requestID == request.id ? $0.message : nil }
    }
    /// Only scenes and animations can be tried before they are imported.
    private var canPreview: Bool {
        if case .effect = request.payload { return false }
        return true
    }
    private var accentColor: Color { format?.accentColor ?? .accentColor }
    private var iconName: String { format?.iconName ?? "doc" }

    private var title: String {
        switch request.payload {
        case .preset(let preset): return preset.name
        case .animation(let scene): return scene.name
        case .effect(let formula): return formula.name
        }
    }

    private var subtitle: String {
        switch request.payload {
        case .effect(let formula): return formula.author.map { String(localized: "by \($0)") } ?? ""
        case .preset(let preset): return preset.fractalType.displayName
        case .animation(let scene):
            let duration = Self.durationFormatter.string(from: scene.totalDuration) ?? LocaleFormat.seconds(scene.totalDuration)
            return String(localized: "\(scene.keyframes.count) keyframes, \(duration)")
        }
    }

    private static let durationFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.minute, .second]
        formatter.unitsStyle = .abbreviated
        formatter.maximumUnitCount = 2
        return formatter
    }()

    var body: some View {
        #if os(iOS)
        // A `.threshfx` explains its kind, which can outgrow a phone's sheet.
        if effect != nil {
            ScrollView { content }
        } else {
            content
        }
        #else
        content
        #endif
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: effect?.effectKind.icon ?? iconName)
                    .font(.system(size: IconSize.xlarge, weight: .semibold))
                    .foregroundStyle(accentColor)
                    .frame(width: 52, height: 52)
                    .background(Circle().fill(accentColor.opacity(0.14)))

                VStack(alignment: .leading, spacing: 4) {
                    Text("Open Threshold File")
                        .font(.headline)
                    Text(request.fileName)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer()
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title)
                            .font(.title3.weight(.semibold))
                            .lineLimit(2)
                        if !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                    Text(fileKind)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accentColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(accentColor.opacity(0.13)))
                }

                if let description = effect?.formulaDescription, !description.isEmpty {
                    Text(description.localizedDisplay)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let effect {
                    effectExplanation(effect)
                }

                VStack(spacing: 7) {
                    ForEach(detailRows, id: \.0) { label, value in
                        HStack(alignment: .firstTextBaseline) {
                            Text(label.localizedDisplay)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 12)
                            Text(value)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.07)))
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12).fill(accentColor.opacity(0.07)))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(accentColor.opacity(0.18), lineWidth: 1)
            )

            HStack(spacing: 10) {
                Button(role: .cancel) {
                    onCancel()
                } label: {
                    Label("Cancel", systemImage: AppIcons.xmark)
                }
                // The sheet uses .interactiveDismissDisabled(), so wire Esc
                // explicitly to the Cancel action as the keyboard escape hatch.
                .keyboardShortcut(.cancelAction)

                Spacer()

                if canPreview {
                    Button {
                        onPreview()
                    } label: {
                        Label("Preview", systemImage: AppIcons.eye)
                    }
                    .buttonStyle(.bordered)
                }

                Button {
                    onImport()
                } label: {
                    Label("Import", systemImage: AppIcons.squareAndArrowDown)
                }
                .buttonStyle(.borderedProminent)
                .tint(accentColor)
            }
        }
        .padding(18)
        #if os(iOS)
        .frame(maxWidth: 440)
        #else
        .frame(width: 440)
        #endif
    }

    /// What this kind of effect is and what importing it changes right now.
    /// The wording comes from `EffectKind.guide` and `EffectImportImpact`.
    @ViewBuilder
    private func effectExplanation(_ effect: EmbeddedFormula) -> some View {
        let guide = effect.effectKind.guide
        let impact = EffectImportImpact(kind: effect.effectKind,
                                        context: appModel.effectImportContext(for: effect))
        VStack(alignment: .leading, spacing: 8) {
            explanationRow("questionmark.circle", String(localized: "What it is"), guide.summary)
            explanationRow("clock", String(localized: "When it runs"), guide.runs)
            explanationRow("mappin.and.ellipse", String(localized: "Where you'll find it"), guide.location)
            explanationRow("square.stack", String(localized: "How many"), guide.capacity)
            explanationRow("hammer", String(localized: "Compiling"), guide.compile)
            Divider()
            explanationRow(impact.appliesToScene ? "arrow.triangle.swap" : "exclamationmark.triangle",
                           String(localized: "Importing now"), impact.change,
                           tint: impact.appliesToScene ? accentColor : .orange)
            if let note = impact.libraryNote {
                explanationRow(impact.overwritesLibraryEntry ? "exclamationmark.triangle" : "books.vertical",
                               String(localized: "Library"), note,
                               tint: impact.overwritesLibraryEntry ? .orange : .secondary)
            }
            if let failureMessage {
                Divider()
                // A compile failure carries the whole Metal log; scroll it so
                // Cancel and Import stay on screen.
                let failure = explanationRow("xmark.octagon", String(localized: "Not imported"), failureMessage, tint: .red)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ViewThatFits(in: .vertical) {
                    failure
                    ScrollView { failure }
                }
                .frame(maxHeight: 140)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.07)))
    }

    private func explanationRow(_ icon: String, _ label: String, _ text: String,
                                tint: Color = .secondary) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(tint)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(text)
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var detailRows: [(String, String)] {
        switch request.payload {
        case .effect(let formula):
            return [
                (String(localized: "Format"), ".\(request.fileExtension)"),
                (String(localized: "Function"), ThreshFXEffect.entry(kind: formula.effectKind, stem: formula.functionStem)),
                (String(localized: "Parameters"), "\(formula.params.count)")
            ]
        case .preset(let preset):
            if let effect {
                // A fractal `.threshfx`: the same facts as the other kinds.
                return [
                    (String(localized: "Format"), ".\(request.fileExtension)"),
                    (String(localized: "Function"), ThreshFXEffect.entry(kind: effect.effectKind, stem: effect.functionStem)),
                    (String(localized: "Parameters"), "\(effect.params.count)"),
                    (String(localized: "Iterations"), "\(preset.fractalIterations)")
                ]
            }
            let musicEnabled = preset.audioReactiveConfig?.fractalAudioReactiveEnabled ?? !(preset.musicReactiveMappings?.isEmpty ?? true)
            return [
                (String(localized: "Format"), ".\(request.fileExtension)"),
                (String(localized: "Iterations"), "\(preset.fractalIterations)"),
                (String(localized: "Ray Steps"), "\(preset.maxRaySteps)"),
                (String(localized: "Music Reactive"), musicEnabled ? String(localized: "Yes") : String(localized: "No"))
            ]
        case .animation(let scene):
            return [
                (String(localized: "Format"), ".\(request.fileExtension)"),
                (String(localized: "Looping"), scene.isLooping ? String(localized: "Yes") : String(localized: "No")),
                (String(localized: "Fractal"), scene.fractalType?.displayName ?? String(localized: "Scene default")),
                (String(localized: "Song"), scene.attachedSong.map { "\($0.title) - \($0.artist)" } ?? String(localized: "None"))
            ]
        }
    }
}

// MARK: - FPS Indicator (isolated to prevent 90Hz invalidation of ContentView)

/// Which engine draws the scene, at the foot of every page.
struct EngineNameLabel: View {
    private var isVerified: Bool { EngineTrialSwitch.shared.enabled && EngineTrialSwitch.shared.status.isDrawing }

    var body: some View {
        Label(isVerified ? EngineTrialSwitch.verifiedName : EngineTrialSwitch.standardName,
              systemImage: isVerified ? "checkmark.seal.fill" : "cube")
            .font(.caption)
            .foregroundStyle(isVerified ? Color.cyan : .secondary)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .help("The engine that is drawing the scene.")
    }
}
/// Says over the viewport for a few seconds which engine draws, each time that changes. A headset draws its own in the scene.
struct EngineNoticeView: View {
    @State private var shown: EngineTrialSwitch.Notice?

    var body: some View {
        ZStack {
            if let shown {
                Text(shown.text)
                    .font(.callout.weight(.semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(.regularMaterial, in: Capsule())
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, 14)
        .allowsHitTesting(false)
        .task(id: EngineTrialSwitch.shared.notice) {
            guard let notice = EngineTrialSwitch.shared.notice, notice != shown else { return }
            withAnimation(.easeOut(duration: 0.25)) { shown = notice }
            AccessibilityNotification.Announcement(notice.text).post()
            do { try await Task.sleep(for: .seconds(3.5)) } catch { return }   // another one takes its place
            withAnimation(.easeIn(duration: 0.25)) { shown = nil }
            EngineTrialSwitch.shared.notice = nil
        }
    }
}

/// Standalone view that reads `renderMetrics.fps` so the ~2Hz render-loop updates
/// only invalidate this small capsule, not the entire ContentView tree.
struct FPSIndicatorView: View {
    @AppStorage("ContentView.showFrameGapsInHUD") private var showFrameGapsInHUD = false
    @Environment(AppModel.self) private var appModel

    private var fps: Double { appModel.renderMetrics.fps }
    private var gpuMs: Double { appModel.renderMetrics.gpuFrameMs }
    private var p95GapMs: Double { appModel.renderMetrics.frameGapP95Ms }
    private var p99GapMs: Double { appModel.renderMetrics.frameGapP99Ms }
    private var hitchCount: Int { appModel.renderMetrics.hitchCount }

    private var fpsColor: Color {
        if fps <= 0 { return .secondary }
        if fps >= 85 { return .green }
        else if fps >= 60 { return .yellow }
        else if fps >= 45 { return .orange }
        else { return .red }
    }

    /// GPU-cost color by frame-time budget: green = ample headroom, yellow = fits
    /// a 60 fps frame, orange = only a 30 fps frame, red = over even that.
    private var gpuColor: Color {
        if gpuMs <= 0 { return .secondary }
        if gpuMs < 8 { return .green }
        else if gpuMs < 16.6 { return .yellow }
        else if gpuMs < 33 { return .orange }
        else { return .red }
    }

    var body: some View {
        let metrics = appModel.renderMetrics
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                if EngineTrialSwitch.shared.enabled && EngineTrialSwitch.shared.status.isDrawing {
                    // The same mark as at the foot of every page.
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(Color.cyan)
                        .help("The engine that is drawing the scene.")
                        .accessibilityLabel(Text(EngineTrialSwitch.verifiedName))
                }
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(metrics.fpsReadout)
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .foregroundStyle(fpsColor)
                    Text(metrics.fpsLabel)
                }
                if gpuMs > 0 {
                    Text("GPU \(gpuMs, specifier: "%.1f") ms")
                        .foregroundStyle(gpuColor)
                        .help("GPU time per frame. Under 16.7 ms fits a 60 FPS frame.")
                }
                Rectangle().fill(.white.opacity(0.3)).frame(width: 1, height: 12)
                Text(metrics.upscalerPath.localizedDisplay)
                    .foregroundStyle(metrics.upscalerPath.hasPrefix("Temporal") ? Color.mint : .white)
                    .help("Active presentation path")
                pipelineStatus
            }
            if showFrameGapsInHUD && p99GapMs > 0 && !metrics.fpsIsRenderRate {
                Text("p95 \(p95GapMs, specifier: "%.1f") · p99 \(p99GapMs, specifier: "%.1f") ms · \(hitchCount) hitches")
                    .font(.caption2)
                    .foregroundStyle(p99GapMs > 33.3 ? Color.orange : .white.opacity(0.75))
                    .help("Rolling presented-frame gap percentiles and cumulative gaps over 33.3 ms (or twice the recent median).")
            }
        }
        .font(.caption.bold())
        .monospacedDigit()
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.black.opacity(0.84), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.white.opacity(0.2)))
    }

    // Both flags are written outside observation by the renderer.
    private var pipelineStatus: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            let specialized = appModel.isUsingSpecializedPipeline
            let bake = appModel.shaderBakeState
            HStack(spacing: 6) {
                Image(systemName: specialized ? AppIcons.boltFill : AppIcons.boltSlash)
                    .foregroundStyle(specialized ? Color.green : .orange)
                    .help(specialized ? Text("Specialized pipeline") : Text("Generic pipeline"))
                    .accessibilityLabel(specialized ? Text("Specialized pipeline") : Text("Generic pipeline"))
                ShaderBakeIcon(state: bake)
                    .frame(width: 16)
                    .foregroundStyle(bake == .off ? Color.white.opacity(0.5) : .yellow)
                    .help(Text("Bake Parameters — \(Text(bake.title))"))
                    .accessibilityLabel("Bake Parameters")
                    .accessibilityValue(Text(bake.title))
            }
        }
    }
}

// MARK: - Render Diagnostics (isolated to RenderMetrics observation)

/// Bottom-bar performance strip (menu chrome). A standalone View so the ~2 Hz
/// `renderMetrics` churn invalidates ONLY this strip, not the whole controls
/// surface — the previous inline computed property made the entire ContentView
/// re-evaluate at 2 Hz whenever the strip was shown. (FPSIndicatorView
/// precedent.)
struct BottomPerformanceStripView: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        let metrics = appModel.renderMetrics
        return HStack(spacing: 10) {
            metric(metrics.fpsLabel, metrics.fpsReadout, color: fpsColor)
            metric("GPU", metrics.gpuFrameMs > 0 ? String(format: "%.1f", locale: .current, metrics.gpuFrameMs) : "—", color: .cyan)
            metric("Q", metrics.renderQuality > 0 ? Double(metrics.renderQuality).formatted(.percent.precision(.fractionLength(0))) : "—", color: .blue)
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background(Capsule().fill(Color.secondary.opacity(0.10)))
        .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.18), lineWidth: 1))
        .accessibilityLabel("Performance")
    }

    private var fpsColor: Color {
        let fps = appModel.renderMetrics.fps
        if fps >= 85 { return .green }
        if fps >= 60 { return .yellow }
        return .red
    }

    private func metric(_ label: String, _ value: String, color: Color) -> some View {
        VStack(spacing: 0) {
            Text(value)
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(color)
            Text(label)
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .frame(minWidth: 34)
    }
}

// MARK: - Render Diagnostics (isolated to RenderMetrics observation)

/// Live readout of the actual render resolution and quality. Reads
/// `renderMetrics` so its low-frequency updates only invalidate this view.
/// Lets the user confirm in-headset that the drawable is at native resolution
/// and watch the render quality track the resolution slider.
struct RenderDiagnosticsView: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        let metrics = appModel.renderMetrics
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: AppIcons.viewfinder).font(.caption)
                Text("Render diagnostics").font(.headline)
            }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 3) {
                GridRow {
                    Text("Drawable").foregroundStyle(.secondary)
                    Text(metrics.drawableWidth > 0
                         ? "\(metrics.drawableWidth) × \(metrics.drawableHeight) px"
                         : "—")
                }
                GridRow {
                    Text("Render quality").foregroundStyle(.secondary)
                    Text(metrics.renderQuality > 0 ? Double(metrics.renderQuality).formatted(.percent.precision(.fractionLength(0))) : "—")
                }
                GridRow {
                    Text("Path").foregroundStyle(.secondary)
                    Text(metrics.renderPath)
                }
                GridRow {
                    Text("Upscaler").foregroundStyle(.secondary)
                    Text(metrics.upscalerPath.localizedDisplay)
                }
                GridRow {
                    Text("Foveation").foregroundStyle(.secondary)
                    Text(metrics.foveationEnabled ? "on" : "off")
                }
            }
            .font(.caption.monospacedDigit())
        }
    }
}

/// Live performance dashboard for the Performance ▸ Metrics sub-tab. Reads
/// `renderMetrics` + `cache.live*` directly (like RenderDiagnosticsView) so only
/// this view re-renders each frame — the surrounding controls stay static.
struct PerformanceMetricsView: View {
    @Environment(AppModel.self) private var appModel
    var cache: ControlStateStore

    // Force Recompile — embedded in this card (developer/debug).
    @State private var isRecompilingShaders = false
    @State private var shaderRecompileStatus: String?
    @State private var showsDiagnostics = false

    private func fpsColor(_ fps: Double) -> Color {
        if fps >= 85 { return .green }
        if fps >= 60 { return .yellow }
        return .orange
    }

    /// Drives `BenchmarkManager.liveStepMeasurement` (arms the in-kernel counter)
    /// alongside the observable UI flag. Clears the stale reading when turned off.
    private var stepProfilingBinding: Binding<Bool> {
        Binding(
            get: { appModel.renderMetrics.stepProfilingEnabled },
            set: { on in
                appModel.renderMetrics.stepProfilingEnabled = on
                BenchmarkManager.shared.liveStepMeasurement = on
                if !on { appModel.renderMetrics.avgStepsPerPixel = 0 }
            }
        )
    }

    var body: some View {
        let m = appModel.renderMetrics
        VStack(alignment: .leading, spacing: 12) {
            // Hero: big FPS + the headline frame numbers beside it.
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(m.fpsReadout)
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(fpsColor(m.fps))
                    Text(m.fpsLabel)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Divider().frame(height: 36)
                VStack(alignment: .leading, spacing: 3) {
                    metricLine("GPU frame", m.gpuFrameMs > 0 ? LocaleFormat.milliseconds(m.gpuFrameMs) : "—")
                    metricLine("Path", m.renderPath)
                }
                .font(.caption.monospacedDigit())
                Spacer(minLength: 0)
            }

            // Tiles — the marching/shape numbers people tune against.
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                StatBox(label: "Iterations", value: "\(cache.liveFractalIterations)", color: .cyan)
                StatBox(label: "Ray Steps", value: "\(cache.liveMaxRaySteps)", color: .cyan)
                StatBox(label: "Scale", value: String(format: "%.2f", locale: .current, cache.liveFractalScale), color: .teal)
                StatBox(label: "Detail", value: String(format: "%.1f×", locale: .current, cache.liveDetailScale), color: .teal)
                StatBox(label: "Quality",
                        value: m.renderQuality > 0 ? Double(m.renderQuality).formatted(.percent.precision(.fractionLength(0))) : "—",
                        color: .blue)
                #if os(visionOS)
                StatBox(label: "Foveation",
                        value: m.foveationEnabled ? String(localized: "On") : String(localized: "Off"),
                        color: m.foveationEnabled ? .green : .gray)
                #else
                // Only Vision Pro foveates; elsewhere the slot shows the
                // render target the GPU actually draws into.
                StatBox(label: "Drawable",
                        value: m.drawableWidth > 0 ? "\(m.drawableWidth)×\(m.drawableHeight)" : "—",
                        color: .blue)
                #endif
            }

            // Measurement and developer tools stay folded away until needed.
            DisclosureGroup(isExpanded: $showsDiagnostics) {
                VStack(alignment: .leading, spacing: 12) {
                    // Measured cost: how many march steps a converged pixel
                    // actually took, averaged over the frame's hit rays. "Ray
                    // Steps" above is only the budget.
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("Avg steps to converge")
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Toggle("Profile", isOn: stepProfilingBinding)
                                .toggleStyle(.switch)
                                .controlSize(.mini)
                                .labelsHidden()
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(m.stepProfilingEnabled
                                 ? (m.avgStepsPerPixel > 0 ? String(format: "%.1f", locale: .current, m.avgStepsPerPixel) : "…")
                                 : "—")
                                .font(.system(size: 30, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.orange)
                            Text("/ \(cache.liveMaxRaySteps) budget")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                        Text(m.stepProfilingEnabled
                             ? "Live GPU step count — adds per-ray atomic overhead, so the frame-time above is inflated while profiling is on."
                             : "Off. Enable to measure the real march steps per converged pixel.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))

                    #if os(visionOS)
                    HStack {
                        Text("Drawable").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Text(m.drawableWidth > 0 ? "\(m.drawableWidth) × \(m.drawableHeight) px" : "—")
                            .font(.caption.monospacedDigit())
                    }

                    // The coordinate spaces the compute ray reconstruction
                    // works in, for diagnosing foveated distortion.
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Foveation decode (eye 0)")
                            .font(.caption2).foregroundStyle(.secondary)
                        Text(m.foveationDecode)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(m.foveationDecode.contains("MISMATCH") ? .orange : .secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    #endif

                    HStack(alignment: .firstTextBaseline) {
                        Button {
                            isRecompilingShaders = true; shaderRecompileStatus = nil
                            Task {
                                let result = await appModel.forceShaderRecompile()
                                await MainActor.run { shaderRecompileStatus = result; isRecompilingShaders = false }
                            }
                        } label: {
                            HStack {
                                if isRecompilingShaders {
                                    ProgressView().scaleEffect(0.7).frame(width: 16, height: 16)
                                } else {
                                    Image(systemName: AppIcons.arrowTriangle2Circlepath)
                                }
                                Text(isRecompilingShaders ? "Recompiling..." : "Force Recompile")
                            }
                        }
                        .buttonStyle(.bordered).tint(.cyan).disabled(isRecompilingShaders)
                        .help("Rebuilds pipeline states and recompiles the active custom .threshfx formula from source.")
                        Spacer(minLength: 0)
                    }

                    if let status = shaderRecompileStatus {
                        Text(status).font(.caption2).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.top, 8)
            } label: {
                Label("Diagnostics", systemImage: AppIcons.wrenchAndScrewdriver)
                    .font(.subheadline.weight(.semibold))
            }
            .tint(.cyan)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(Color.cyan.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }

    private func metricLine(_ label: String, _ value: String) -> some View {
        HStack(spacing: 6) {
            Text(label.localizedDisplay).foregroundStyle(.secondary)
            Spacer(minLength: 10)
            Text(value).fontWeight(.semibold).lineLimit(1)
        }
    }
}
