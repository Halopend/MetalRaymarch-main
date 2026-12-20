//
//  ReorderDrag.swift
//  Threshold
//
//  Drag-to-reorder for card lists: the platform drag source (it reports when a
//  drag ends, which SwiftUI's onDrag does not on iOS / visionOS), the floating
//  chip, the drop delegate, and the animated gap a hovered card opens.
//  Shared by the transformation stack and the Post Processing layers.
//

import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Where a reorder drag would land: a gap before (`.top`) or after (`.bottom`)
/// the card keyed `key` (an op's UUID, or a group's UUID).
struct ReorderGap: Equatable {
    let key: UUID
    let edge: VerticalEdge
}

/// Wraps a stack card with its drop target and the two collapsible gap slots.
/// The gap grows from zero height inside the state change's animation, so the
/// cards around it slide apart instead of the space appearing at once.
struct ReorderSlot: ViewModifier {
    let key: UUID
    let gap: ReorderGap?
    let gapHeight: CGFloat
    let isDragSource: Bool
    let onHeight: (CGFloat) -> Void
    let delegate: ReorderDropDelegate

    /// The list's spacing, so an open gap reads as one card slot.
    var spacing: CGFloat = 10

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            gapSlot(edge: .top)
            content
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeight($0) }
                .opacity(isDragSource ? 0.35 : 1)
            gapSlot(edge: .bottom)
        }
        // The open gap belongs to this card's drop area. When a card is dragged
        // UP, the gap opens above the hovered card and pushes it down, so the
        // finger ends up over the gap; if the gap weren't part of the target
        // the hover would end, the gap close, the card slide back under the
        // finger and the gap reopen — a flicker loop.
        .contentShape(Rectangle())
        .onDrop(of: [UTType.text], delegate: delegate)
    }

    private func gapSlot(edge: VerticalEdge) -> some View {
        let isOpen = gap?.key == key && gap?.edge == edge
        return RoundedRectangle(cornerRadius: 10)
            .fill(Color.accentColor.opacity(0.08))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.accentColor.opacity(0.55),
                                  style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
            )
            .frame(height: gapHeight)
            .padding(edge == .top ? .bottom : .top, spacing)
            // Collapsed to zero height when closed; anchored to the card so the
            // slot unfolds away from it.
            .frame(height: isOpen ? gapHeight + spacing : 0,
                   alignment: edge == .top ? .bottom : .top)
            .clipped()
            .opacity(isOpen ? 1 : 0)
            .accessibilityHidden(true)
    }
}

/// The floating chip shown under the finger / pointer during a reorder drag.
struct ReorderDragPreview: View {
    let subject: String

    var body: some View {
        Label(subject, systemImage: "line.3.horizontal")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color.mint.opacity(0.35)))
            .overlay(Capsule().strokeBorder(Color.mint.opacity(0.7), lineWidth: 1))
    }
}

#if canImport(UIKit)
/// Starts reorder drags through `UIDragInteraction` rather than SwiftUI's
/// `onDrag`, because only the UIKit delegate reports when a drag ends on
/// iOS / visionOS 26 (`didEndWith` fires for a drop, a cancel, or a release
/// outside every target). That end edge is what keeps the controls faded for
/// the full drag. Drops still land on the SwiftUI `DropDelegate`s.
struct ReorderDragSource: UIViewRepresentable {
    let payload: String
    let preview: ReorderDragPreview
    let onBegin: () -> Void
    let onEnd: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(source: self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let interaction = UIDragInteraction(delegate: context.coordinator)
        interaction.isEnabled = true   // off by default on iPhone
        view.addInteraction(interaction)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.source = self
        context.coordinator.colorScheme = context.environment.colorScheme
    }

    @MainActor
    final class Coordinator: NSObject, UIDragInteractionDelegate {
        var source: ReorderDragSource
        var colorScheme: SwiftUI.ColorScheme = .dark
        private var isDragging = false

        init(source: ReorderDragSource) { self.source = source }

        func dragInteraction(_ interaction: UIDragInteraction,
                             itemsForBeginning session: UIDragSession) -> [UIDragItem] {
            [UIDragItem(itemProvider: NSItemProvider(object: source.payload as NSString))]
        }

        func dragInteraction(_ interaction: UIDragInteraction, sessionWillBegin session: UIDragSession) {
            isDragging = true
            source.onBegin()
        }

        func dragInteraction(_ interaction: UIDragInteraction, session: UIDragSession,
                             didEndWith operation: UIDropOperation) {
            guard isDragging else { return }
            isDragging = false
            source.onEnd()
        }

        func dragInteraction(_ interaction: UIDragInteraction,
                             sessionIsRestrictedToDraggingApplication session: UIDragSession) -> Bool {
            true
        }

        func dragInteraction(_ interaction: UIDragInteraction,
                             sessionAllowsMoveOperation session: UIDragSession) -> Bool {
            true
        }

        func dragInteraction(_ interaction: UIDragInteraction, previewForLifting item: UIDragItem,
                             session: UIDragSession) -> UITargetedDragPreview? {
            guard let view = interaction.view, view.window != nil else { return nil }
            let renderer = ImageRenderer(content: source.preview
                .environment(\.colorScheme, colorScheme))
            renderer.scale = view.traitCollection.displayScale
            guard let image = renderer.uiImage else { return nil }
            let imageView = UIImageView(image: image)
            imageView.frame = CGRect(origin: .zero, size: image.size)
            let parameters = UIDragPreviewParameters()
            parameters.backgroundColor = .clear
            parameters.visiblePath = UIBezierPath(roundedRect: imageView.bounds,
                                                  cornerRadius: image.size.height / 2)
            let target = UIDragPreviewTarget(container: view,
                                             center: CGPoint(x: view.bounds.midX, y: view.bounds.midY))
            return UITargetedDragPreview(view: imageView, parameters: parameters, target: target)
        }
    }
}
#elseif canImport(AppKit)
/// Mac counterpart: an AppKit dragging session, whose `endedAt` callback
/// reports the end of every drag (drop, cancel, or release outside a target).
struct ReorderDragSource: NSViewRepresentable {
    let payload: String
    let preview: ReorderDragPreview
    let onBegin: () -> Void
    let onEnd: () -> Void

    func makeNSView(context: Context) -> DragSourceView {
        let view = DragSourceView()
        view.source = self
        view.colorScheme = context.environment.colorScheme
        return view
    }

    func updateNSView(_ nsView: DragSourceView, context: Context) {
        nsView.source = self
        nsView.colorScheme = context.environment.colorScheme
    }

    final class DragSourceView: NSView, NSDraggingSource {
        var source: ReorderDragSource?
        var colorScheme: SwiftUI.ColorScheme = .dark
        private var mouseDownLocation: NSPoint?
        private var isDragging = false

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            mouseDownLocation = convert(event.locationInWindow, from: nil)
        }

        override func mouseUp(with event: NSEvent) {
            mouseDownLocation = nil
        }

        override func mouseDragged(with event: NSEvent) {
            guard !isDragging, let start = mouseDownLocation, let source else { return }
            let point = convert(event.locationInWindow, from: nil)
            guard hypot(point.x - start.x, point.y - start.y) > 3 else { return }
            mouseDownLocation = nil

            let item = NSDraggingItem(pasteboardWriter: source.payload as NSString)
            let renderer = ImageRenderer(content: source.preview
                .environment(\.colorScheme, colorScheme))
            renderer.scale = window?.backingScaleFactor ?? 2
            if let image = renderer.nsImage {
                let frame = NSRect(x: point.x - image.size.width / 2,
                                   y: point.y - image.size.height / 2,
                                   width: image.size.width, height: image.size.height)
                item.setDraggingFrame(frame, contents: image)
            } else {
                item.setDraggingFrame(bounds, contents: nil)
            }
            isDragging = true
            source.onBegin()
            beginDraggingSession(with: [item], event: event, source: self)
        }

        func draggingSession(_ session: NSDraggingSession,
                             sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .withinApplication ? [.move, .generic] : []
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint,
                             operation: NSDragOperation) {
            guard isDragging else { return }
            isDragging = false
            source?.onEnd()
        }
    }
}
#endif

struct ReorderDropDelegate: DropDelegate {
    let isValid: () -> Bool
    let onEnter: () -> Void
    let onExit: () -> Void
    let onPerform: () -> Bool

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [UTType.text])
    }

    func dropEntered(info: DropInfo) { onEnter() }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: isValid() ? .move : .forbidden)
    }

    func dropExited(info: DropInfo) { onExit() }

    func performDrop(info: DropInfo) -> Bool { onPerform() }
}
