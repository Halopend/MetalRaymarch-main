//
//  DragSmoothing.swift
//  Threshold
//
//  Damping for dragged parameters. A drag no longer writes its value
//  directly: it sets a target, and a critically damped spring carries the
//  parameter to it over the next few frames. The control keeps drawing the
//  target, so the thumb stays under the pointer while the picture eases.
//

import Foundation
import Observation
import QuartzCore
#if os(macOS)
import AppKit
#endif

/// A critically damped spring, the fastest approach to a target that never
/// overshoots. Integrated in closed form, so the path is the same at any
/// frame rate.
struct DampedSpring: Equatable, Sendable {
    var value: Double
    var velocity = 0.0

    /// - Parameter smoothTime: roughly the lag behind a steadily moving
    ///   target, in seconds. A step is 95% done after about 2.4 times this.
    mutating func step(toward target: Double, smoothTime: Double, dt: Double) {
        guard smoothTime > 0, dt > 0, value.isFinite, velocity.isFinite else {
            value = target
            velocity = 0
            return
        }
        let omega = 2 / smoothTime
        let offset = value - target
        let decay = exp(-omega * dt)
        let carried = (velocity + omega * offset) * dt
        let next = target + (offset + carried) * decay
        velocity = (velocity - omega * carried) * decay
        // A target that reverses under a moving value must not be passed.
        if offset == 0 || (offset > 0) != (next > target) {
            value = target
            velocity = 0
        } else {
            value = next
        }
    }

    /// Close and slow enough, relative to the control's span, to stop.
    func isSettled(at target: Double, span: Double) -> Bool {
        abs(value - target) <= 1e-3 * span && abs(velocity) <= 1e-2 * span
    }
}

/// One control's smoothed drag. The control reports where the drag has put
/// the value with `setTarget`; the smoother writes eased values through the
/// control's own setter until it arrives, then writes the target exactly.
///
/// `target` is observable so the control can draw from it. Everything else a
/// drag changes each frame is left out of observation.
@MainActor @Observable
final class DragSmoother {
    static let smoothTime = 0.10
    /// The longest the value keeps moving after the pointer lifts. Whatever
    /// distance is left then is closed in one write.
    static let releaseLimit = 0.35

    /// Where the drag has put the value; nil when nothing is in flight.
    private(set) var target: Double?
    @ObservationIgnored private var spring = DampedSpring(value: 0)
    @ObservationIgnored private var span = 1.0
    @ObservationIgnored private var write: (Double) -> Void = { _ in }
    @ObservationIgnored private var onSettled: (() -> Void)?
    @ObservationIgnored private var releasedFor: Double?
    @ObservationIgnored private let clock: DragSmoothingClock?

    /// Pass nil to drive the smoother by hand with `advance(by:)`.
    init(clock: DragSmoothingClock? = .shared) {
        self.clock = clock
    }

    /// True between `release` and the value arriving.
    var isReleased: Bool { releasedFor != nil }

    /// - Parameters:
    ///   - current: the parameter's value now, where easing starts from if
    ///     nothing is in flight.
    ///   - span: the size of the control's range, which sets how close counts
    ///     as arrived.
    ///   - write: stores a value in the parameter.
    func setTarget(_ new: Double, from current: Double, span: Double,
                   write: @escaping (Double) -> Void) {
        guard new.isFinite else { return }
        if target == nil { spring = DampedSpring(value: current) }
        self.span = span.isFinite && span > 0 ? span : 1
        self.write = write
        resume()
        if target != new { target = new }
        clock?.add(self)
    }

    /// The pointer is down again: whatever `release` was waiting to run is
    /// dropped, and the editing it would have closed stays open.
    func resume() {
        onSettled = nil
        releasedFor = nil
    }

    /// The pointer lifted. `finish` runs once, after the target itself has
    /// been written; straight away if nothing is in flight.
    func release(then finish: @escaping () -> Void) {
        guard target != nil else {
            resume()
            finish()
            return
        }
        onSettled = finish
        releasedFor = 0
    }

    /// Writes the target now and finishes.
    func settle() {
        if let target {
            stop()
            write(target)
        }
        finishPending()
    }

    /// Drops the target unwritten, for a typed or stepped write that
    /// replaces it, and finishes.
    func cancel() {
        stop()
        finishPending()
    }

    func advance(by elapsed: Double) {
        guard let target else { return }
        // A stalled frame must not teleport the value; a zero one must still move it.
        let dt = min(max(elapsed, 0.001), 0.1)
        spring.step(toward: target, smoothTime: Self.smoothTime, dt: dt)
        // The limit counts real time, so slow frames cannot stretch the tail.
        if let held = releasedFor { releasedFor = held + max(elapsed, 0) }
        if spring.isSettled(at: target, span: span) || (releasedFor ?? 0) >= Self.releaseLimit {
            settle()
        } else {
            write(spring.value)
        }
    }

    private func stop() {
        guard target != nil else { return }
        target = nil
        clock?.remove(self)
    }

    private func finishPending() {
        let finish = onSettled
        resume()
        finish?()
    }
}

/// Steps every smoother in flight once per display frame. The link runs only
/// while something is easing.
@MainActor
final class DragSmoothingClock: NSObject {
    static let shared = DragSmoothingClock()

    private var active: [ObjectIdentifier: DragSmoother] = [:]
    private var link: CADisplayLink?
    private var last: CFTimeInterval?

    func add(_ smoother: DragSmoother) {
        active[ObjectIdentifier(smoother)] = smoother
        if link == nil { start() }
        // With no display to follow, the value goes straight through.
        if link == nil { smoother.settle() }
    }

    func remove(_ smoother: DragSmoother) {
        active[ObjectIdentifier(smoother)] = nil
        if active.isEmpty {
            link?.invalidate()
            link = nil
        }
    }

    /// Lands every value whose pointer has lifted, so a capture of the scene
    /// reads final values. Drags still held are left alone.
    func settleReleased() {
        for smoother in Array(active.values) where smoother.isReleased { smoother.settle() }
    }

    /// Lands everything, held or not.
    func settleAll() {
        for smoother in Array(active.values) { smoother.settle() }
    }

    /// Abandons everything in flight: the values it was heading for belong
    /// to a scene that has been replaced.
    func cancelAll() {
        for smoother in Array(active.values) { smoother.cancel() }
    }

    private func start() {
        #if os(macOS)
        link = (NSApp?.keyWindow?.screen ?? NSScreen.main)?.displayLink(target: self, selector: #selector(tick(_:)))
        #else
        link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        #endif
        last = nil
        link?.add(to: .main, forMode: .common)
    }

    @objc private func tick(_ link: CADisplayLink) {
        let dt = last.map { link.timestamp - $0 } ?? link.duration
        last = link.timestamp
        for smoother in Array(active.values) { smoother.advance(by: dt) }
    }
}
