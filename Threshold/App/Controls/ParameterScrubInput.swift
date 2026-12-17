#if os(iOS)
import SwiftUI
import UIKit

/// A horizontal-only recognizer lets vertical swipes continue scrolling the
/// controls panel. The visual label and fill live in SwiftUI above this input.
struct ParameterScrubInput: UIViewRepresentable {
    @Environment(\.isEnabled) private var isEnabled
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double?
    let title: String
    let display: String
    let onEditingChanged: (Bool) -> Void
    var onDoubleTap: () -> Void = {}
    let isSceneActive: Bool
    /// Starts a drag at a point in the view, given the view's width.
    let makeDrag: (CGPoint, CGFloat) -> SliderZoomDrag
    /// Reports the drag after every movement, with the finger's position in
    /// window coordinates. The owner applies its value and zoom.
    let onDragChanged: (SliderZoomDrag, CGPoint) -> Void

    func makeUIView(context: Context) -> ParameterScrubTouchView {
        ParameterScrubTouchView()
    }

    func updateUIView(_ view: ParameterScrubTouchView, context: Context) {
        view.value = value
        view.range = range
        view.step = step
        view.valueChanged = { value = $0 }
        view.editingChanged = onEditingChanged
        view.doubleTapped = onDoubleTap
        view.makeDrag = makeDrag
        view.dragChanged = onDragChanged
        view.accessibilityLabel = title
        view.accessibilityValue = display
        view.setEnabled(isEnabled && isSceneActive)
    }

    static func dismantleUIView(_ view: ParameterScrubTouchView, coordinator: ()) {
        view.finishEditing()
    }
}

final class ParameterScrubTouchView: UIView, UIGestureRecognizerDelegate {
    var value = 0.0
    var range: ClosedRange<Double> = 0...1
    var step: Double?
    var valueChanged: (Double) -> Void = { _ in }
    var editingChanged: (Bool) -> Void = { _ in }
    var doubleTapped: () -> Void = {}
    var makeDrag: ((CGPoint, CGFloat) -> SliderZoomDrag)?
    var dragChanged: (SliderZoomDrag, CGPoint) -> Void = { _, _ in }
    private var drag: SliderZoomDrag?
    private var isEditing = false
    private var enabled = true
    private lazy var pan = UIPanGestureRecognizer(target: self, action: #selector(scrub(_:)))
    private lazy var doubleTap: UITapGestureRecognizer = {
        let tap = UITapGestureRecognizer(target: self, action: #selector(enterValue))
        tap.numberOfTapsRequired = 2
        return tap
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isAccessibilityElement = true
        accessibilityTraits = .adjustable
        accessibilityHint = String(localized: "Drag horizontally to adjust. Swipe vertically to scroll.")
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
        addGestureRecognizer(doubleTap)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setEnabled(_ enabled: Bool) {
        guard self.enabled != enabled else { return }
        self.enabled = enabled
        pan.isEnabled = enabled
        doubleTap.isEnabled = enabled
        accessibilityTraits = enabled ? .adjustable : [.adjustable, .notEnabled]
        if !enabled { finishEditing() }
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === pan else { return enabled }
        let velocity = pan.velocity(in: self)
        return enabled && abs(velocity.x) > abs(velocity.y)
    }

    @objc private func scrub(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began:
            isEditing = true
            editingChanged(true)
            let location = gesture.location(in: self)
            if let started = makeDrag?(location, bounds.width) {
                drag = started
                dragChanged(started, convert(location, to: nil))
            }
        case .changed:
            move(to: gesture.location(in: self))
        case .ended:
            move(to: gesture.location(in: self))
            finishEditing()
        case .cancelled, .failed:
            finishEditing()
        default:
            break
        }
    }

    @objc private func enterValue() {
        guard enabled, !isEditing else { return }
        doubleTapped()
    }

    private func move(to location: CGPoint) {
        guard var current = drag else { return }
        current.update(to: location, trackWidth: bounds.width)
        drag = current
        dragChanged(current, convert(location, to: nil))
    }

    private func setValue(_ proposed: Double) {
        var result = proposed
        if let step, step > 0 {
            result = range.lowerBound + ((result - range.lowerBound) / step).rounded() * step
        }
        value = min(range.upperBound, max(range.lowerBound, result))
        valueChanged(value)
    }

    func finishEditing() {
        guard isEditing else { return }
        isEditing = false
        drag = nil
        editingChanged(false)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { finishEditing() }
    }

    override func accessibilityIncrement() { adjustAccessibly(direction: 1) }
    override func accessibilityDecrement() { adjustAccessibly(direction: -1) }

    private func adjustAccessibly(direction: Double) {
        guard enabled else { return }
        setValue(value + direction * (step ?? (range.upperBound - range.lowerBound) / 100))
    }
}
#endif
