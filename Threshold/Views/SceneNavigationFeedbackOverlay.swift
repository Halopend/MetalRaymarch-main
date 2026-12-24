//
//  SceneNavigationFeedbackOverlay.swift
//  Threshold
//
//  Transient scene information shown after a successful manual switch.
//

import SwiftUI

enum SceneNavigationFeedbackSettings {
    static let defaultsKey = "ContentView.showSceneNavigationFeedback"
    static let defaultValue = true
}

private struct SceneNavigationFeedbackDismissalID: Equatable {
    let feedbackID: UUID?
    let interactionGeneration: UInt64
    let isInteracting: Bool
    let isEnabled: Bool
}

private struct SceneNavigationFeedbackCard: View {
    private enum NavigationButtonFocus: Hashable {
        case previous
        case next
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AccessibilityFocusState private var focusedNavigationButton: NavigationButtonFocus?
    @GestureState private var dragTranslation: CGSize?

    let feedback: SceneNavigationFeedback
    let instruction: String
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onInteractionChanged: (Bool) -> Void
    /// Set while an opened file is being previewed: the card is pinned as the
    /// active scene, tagged PREVIEW, and its context menu finalizes the import.
    var previewActions: ExternalPreviewActions? = nil

    var body: some View {
        HStack(spacing: 10) {
            navigationButton(
                systemImage: "chevron.left",
                accessibilityLabel: String(localized: "Previous scene"),
                focus: .previous,
                action: onPrevious
            )

            VStack(spacing: 2) {
                HStack(spacing: 6) {
                    if previewActions != nil {
                        Text("PREVIEW")
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                            .tracking(0.5)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Color.orange.opacity(0.22), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                    Text(feedback.sceneName)
                        .font(.headline)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Text(instruction)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.68))
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .gesture(cardDragGesture)
            .accessibilityHidden(true)

            navigationButton(
                systemImage: "chevron.right",
                accessibilityLabel: String(localized: "Next scene"),
                focus: .next,
                action: onNext
            )
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: 480)
        .background(Color.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 18))
        .overlay(
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(Color.orange.opacity(0.42), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.4), radius: 12, y: 5)
        .contentShape(RoundedRectangle(cornerRadius: 18))
        .modifier(ExternalPreviewContextMenu(actions: previewActions))
        .offset(x: cardDragOffset)
        .animation(
            reduceMotion ? nil : .interactiveSpring(response: 0.24, dampingFraction: 0.82),
            value: cardDragOffset
        )
        .onChange(of: isActivelyInteracting) { _, isInteracting in
            onInteractionChanged(isInteracting)
        }
        .onDisappear { onInteractionChanged(false) }
    }

    private var cardDragOffset: CGFloat {
        guard !reduceMotion, let dragTranslation else { return 0 }
        return min(max(dragTranslation.width * 0.22, -28), 28)
    }

    private var isActivelyInteracting: Bool {
        dragTranslation != nil || focusedNavigationButton != nil
    }

    private var cardDragGesture: some Gesture {
        DragGesture(minimumDistance: 14)
            .updating($dragTranslation) { value, state, _ in
                state = value.translation
            }
            .onEnded { value in
                switch SceneSwipeGesturePolicy.sceneStep(
                    for: SIMD2(Float(value.translation.width), Float(value.translation.height))
                ) {
                case -1: onPrevious()
                case 1: onNext()
                default: break
                }
            }
    }

    private func navigationButton(
        systemImage: String,
        accessibilityLabel: String,
        focus: NavigationButtonFocus,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.body.weight(.bold))
                .foregroundStyle(.orange)
                .frame(width: 44, height: 44)
                .background(Color.orange.opacity(0.16), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityFocused($focusedNavigationButton, equals: focus)
    }
}

struct ExternalPreviewActions {
    let onImport: () -> Void
    let onDiscard: () -> Void
}

/// Right-click (macOS) / long-press (iOS) menu that finalizes a previewed file.
/// Also exposed as accessibility actions so VoiceOver users don't need the menu.
private struct ExternalPreviewContextMenu: ViewModifier {
    let actions: ExternalPreviewActions?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let actions {
            content
                .contextMenu {
                    Button {
                        actions.onImport()
                    } label: {
                        Label("Import", systemImage: "square.and.arrow.down")
                    }
                    Divider()
                    Button(role: .destructive) {
                        actions.onDiscard()
                    } label: {
                        Label("Discard Preview", systemImage: AppIcons.xmark)
                    }
                }
                .accessibilityAction(named: "Import") { actions.onImport() }
                .accessibilityAction(named: "Discard Preview") { actions.onDiscard() }
        } else {
            content
        }
    }
}

/// What the scene notices show, shared by the copy in front of the controls
/// panel and the one behind it.
@MainActor
@Observable
final class SceneNavigationFeedbackPresentation {
    /// How long a new notice stays in front of an open panel.
    static let frontInterval: Duration = .milliseconds(1_500)

    fileprivate(set) var feedback: SceneNavigationFeedback?
    fileprivate(set) var interactionGeneration: UInt64 = 0
    fileprivate(set) var isInteracting = false
    /// The latest notice has not had its moment in front yet.
    fileprivate(set) var isNew = false
    fileprivate(set) var noticeID: UUID?

    fileprivate func noteArrival(_ id: UUID?) {
        guard let id, id != noticeID else { return }
        noticeID = id
        isNew = true
    }

    /// Only an open panel needs a front copy. A pinned import preview stays
    /// there, since its card is where the import is finished.
    fileprivate func isInFront(isPanelVisible: Bool, isPreviewing: Bool) -> Bool {
        isPanelVisible && (isNew || isInteracting || isPreviewing)
    }
}

/// The compile progress and scene cards. Place one with `isFrontLayer` false
/// beneath the controls panel; `sceneNavigationFeedbackOverlay` adds the front one.
struct SceneNavigationFeedbackLayer: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(SceneNavigationFeedbackSettings.defaultsKey)
    private var isEnabled = SceneNavigationFeedbackSettings.defaultValue

    let presentation: SceneNavigationFeedbackPresentation
    let isPanelVisible: Bool
    var isFrontLayer = false
    let isObscured: Bool
    let instruction: String
    let bottomPadding: CGFloat

    var body: some View {
        let isInFront = presentation.isInFront(
            isPanelVisible: isPanelVisible,
            isPreviewing: appModel.externalPreviewSession != nil)
        ZStack(alignment: .bottom) {
            if isInFront == isFrontLayer {
                notices.transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: isInFront)
    }

    private var notices: some View {
        VStack(spacing: 10) {
            // Custom formula compile progress: the scene-load path
            // awaits a ~10–40 s MTLLibrary compile on the first
            // activation of a formula, and without this the tap
            // reads as dead. Shown regardless of the scene-feedback
            // preference — it is a progress state, not a nicety.
            if let compileStatus = appModel.customFormulaCompileStatus {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.orange)

                    Text("Compiling custom shader “\(compileStatus.formulaName)”…")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .frame(maxWidth: 480)
                .background(Color.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 18))
                .overlay(
                    RoundedRectangle(cornerRadius: 18)
                        .strokeBorder(Color.orange.opacity(0.42), lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.4), radius: 12, y: 5)
                .transition(.opacity)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Compiling custom shader \(compileStatus.formulaName)")
            }

            // A previewed file is pinned as the active scene for as
            // long as the preview lasts, regardless of the panel
            // preference: the card is where the import is finalized.
            if !isObscured, let session = appModel.externalPreviewSession {
                SceneNavigationFeedbackCard(
                    feedback: SceneNavigationFeedback(
                        id: session.id,
                        direction: .next,
                        sceneName: session.previewSceneName
                    ),
                    instruction: Self.previewInstruction,
                    onPrevious: { navigate(forward: false) },
                    onNext: { navigate(forward: true) },
                    onInteractionChanged: { presentation.isInteracting = $0 },
                    previewActions: ExternalPreviewActions(
                        onImport: { appModel.commitExternalPreview() },
                        onDiscard: { appModel.discardExternalPreview() }
                    )
                )
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                .zIndex(9)
            } else if isEnabled, !isObscured, let feedback = presentation.feedback {
                SceneNavigationFeedbackCard(
                    feedback: feedback,
                    instruction: instruction,
                    onPrevious: { navigate(forward: false) },
                    onNext: { navigate(forward: true) },
                    onInteractionChanged: { presentation.isInteracting = $0 }
                )
                .transition(transition(for: feedback))
                .zIndex(8)
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, bottomPadding)
        .animation(
            reduceMotion ? nil : .easeInOut(duration: 0.18),
            value: appModel.customFormulaCompileStatus
        )
        .animation(
            reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.84),
            value: appModel.externalPreviewSession?.id
        )
    }

    private static var previewInstruction: String {
        #if os(macOS)
        return String(localized: "Right-click to import or discard")
        #else
        return String(localized: "Long-press to import or discard")
        #endif
    }

    private func transition(for feedback: SceneNavigationFeedback) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        let edge: Edge = feedback.direction == .next ? .trailing : .leading
        return .move(edge: edge).combined(with: .opacity)
    }

    private func navigate(forward: Bool) {
        presentation.interactionGeneration &+= 1
        appModel.cycleConfiguredSceneGroupOrStaticScene(forward: forward)
    }
}

private struct SceneNavigationFeedbackOverlayModifier: ViewModifier {
    @Environment(AppModel.self) private var appModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @AppStorage(SceneNavigationFeedbackSettings.defaultsKey)
    private var isEnabled = SceneNavigationFeedbackSettings.defaultValue

    let layer: SceneNavigationFeedbackLayer
    /// Changes when the user taps the artwork. The card then leaves at once
    /// instead of waiting out its timer, clearing the way for the menu.
    let dismissalTrigger: Int

    private var presentation: SceneNavigationFeedbackPresentation { layer.presentation }

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) { layer }
            .onChange(of: appModel.customFormulaCompileStatus?.id, initial: true) { _, id in
                presentation.noteArrival(id)
            }
            .onChange(of: presentation.feedback?.id) { _, id in
                presentation.noteArrival(id)
            }
            .task(id: presentation.noticeID) {
                guard presentation.isNew else { return }
                // VoiceOver needs longer to reach the card's buttons.
                let interval = voiceOverEnabled ? .seconds(8) : SceneNavigationFeedbackPresentation.frontInterval
                do { try await Task.sleep(for: interval) } catch { return }
                presentation.isNew = false
            }
            .onChange(of: appModel.externalPreviewSession?.id) { _, sessionID in
                // The pinned preview card supersedes any transient scene
                // feedback; don't let a stale one reappear once it ends.
                guard sessionID != nil else { return }
                presentation.feedback = nil
            }
            .onChange(of: appModel.sceneNavigationFeedback) { _, feedback in
                guard isEnabled, let feedback else { return }
                withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.84)) {
                    presentation.feedback = feedback
                }
            }
            .onChange(of: dismissalTrigger) {
                guard presentation.feedback != nil, !presentation.isInteracting else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                    presentation.feedback = nil
                }
            }
            .onChange(of: isEnabled) { _, enabled in
                guard !enabled else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                    presentation.feedback = nil
                }
            }
            .task(id: SceneNavigationFeedbackDismissalID(
                feedbackID: presentation.feedback?.id,
                interactionGeneration: presentation.interactionGeneration,
                isInteracting: presentation.isInteracting,
                isEnabled: isEnabled
            )) {
                guard isEnabled, !presentation.isInteracting, let feedbackID = presentation.feedback?.id else { return }
                do {
                    try await Task.sleep(for: .milliseconds(voiceOverEnabled ? 8_000 : 2_800))
                } catch {
                    return
                }
                guard presentation.feedback?.id == feedbackID else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                    presentation.feedback = nil
                }
            }
            .task(id: appModel.sceneNavigationFeedback?.id) {
                guard let feedback = appModel.sceneNavigationFeedback else { return }
                do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
                guard appModel.sceneNavigationFeedback?.id == feedback.id else { return }
                PlatformAccessibilityAdapter.announce(String(localized: "Scene loaded: \(feedback.sceneName)"))
            }
    }
}

extension View {
    /// Adds the front copy of the notices, and runs their timers.
    func sceneNavigationFeedbackOverlay(
        _ layer: SceneNavigationFeedbackLayer,
        dismissalTrigger: Int = 0
    ) -> some View {
        var front = layer
        front.isFrontLayer = true
        return modifier(SceneNavigationFeedbackOverlayModifier(
            layer: front, dismissalTrigger: dismissalTrigger))
    }
}

private extension ExternalFileImportRequest {
    var previewSceneName: String {
        let name: String
        switch payload {
        case .preset(let preset): name = preset.name
        case .animation(let scene): name = scene.name
        // Effects are never previewed; named for completeness.
        case .effect(let formula): name = formula.name
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fileName : trimmed
    }
}
