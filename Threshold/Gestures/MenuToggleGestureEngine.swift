import Foundation
import simd

private struct MenuToggleGestureState {
    var isActive = false
    /// The pose has been reached and is being held, but has not fired yet.
    var isCandidate = false
    var holdTimer: Float = 0
    var cooldown: Float = 0
    /// Tracked samples at or above the activation threshold in this attempt.
    var samplesAboveActivate = 0

    mutating func releasePose() {
        isActive = false
        isCandidate = false
        holdTimer = 0
        samplesAboveActivate = 0
    }
}

/// One contact reading that survives short tracking gaps. Curling a finger
/// onto the palm, or covering a wrist, hides that joint from the headset's
/// cameras, so the reading goes missing just as the gesture is made. A missing
/// joint says nothing about the pose, so the last reading stands for a while.
private struct HeldContact {
    private(set) var value: Float = 0
    private var age: Float = 0

    mutating func update(_ reading: Float?, deltaTime: Float, maximumAge: Float) {
        if let reading {
            value = reading
            age = 0
        } else {
            age += deltaTime
            if age > maximumAge { value = 0 }
        }
    }
}

final class MenuToggleGestureEngine {
    private static let activationDebounceSamples = 2
    /// How long a reading outlives its joint before the gesture has fired.
    private static let approachGrace: Float = 0.15
    /// How long it does once fired, when the whole hand is lost. Longer, so a
    /// hand that comes back still curled does not toggle the menu again.
    private static let firedGrace: Float = 0.75

    private var state = MenuToggleGestureState()
    private var middleContact = HeldContact()
    private var ringContact = HeldContact()
    private var leftTapsRightContact = HeldContact()
    private var rightTapsLeftContact = HeldContact()
    /// True for the full hysteresis-delimited recovery pose, including its
    /// debounce/hold and post-activation frames. GestureProcessor uses this to
    /// prevent the same held pose from leaking into per-finger shortcuts.
    private(set) var isClaimingPose = false
    private(set) var lastActivationHand: GestureHandMode?
    #if DEBUG
    private var debugFrameCounter: Int = 0
    #endif

    func reset() {
        state = MenuToggleGestureState()
        middleContact = HeldContact()
        ringContact = HeldContact()
        leftTapsRightContact = HeldContact()
        rightTapsLeftContact = HeldContact()
        isClaimingPose = false
        lastActivationHand = nil
    }

    func process(context: GestureContext, configuration: GestureConfigurationSnapshot) -> [GestureOperation] {
        lastActivationHand = nil
        if state.cooldown > 0 {
            state.cooldown = max(0, state.cooldown - context.deltaTime)
        }

        guard configuration.menuToggleEnabled else {
            state.releasePose()
            isClaimingPose = false
            return []
        }

        let mode = configuration.menuToggleMode
        updateContacts(context: context)

        let primaryStrength = menuToggleStrength(for: mode)
        let primaryThresholds = menuToggleThresholds(for: mode)

        // Middle-finger fallback ensures menu recovery is always possible from
        // modes that don't otherwise involve the middle finger. Skip it for
        // modes that already use middle (otherwise we double-count and bypass
        // the selective deadzone, which keeps `state.isActive` stuck high
        // because a relaxed hand reads ~0.2 on the raw middle-touch metric).
        let mode_usesMiddle: Bool = {
            switch mode {
            case .middleAndRingToPalm, .middleOrRingToPalm:
                return true
            case .wristTap:
                return false
            }
        }()

        let strength: Float
        let thresholds: (activate: Float, release: Float)
        var middleFallbackWon = false
        if mode_usesMiddle {
            strength = primaryStrength
            thresholds = primaryThresholds
        } else {
            // Apply the same selective deadzone the primary modes use so a
            // relaxed middle finger doesn't latch `state.isActive` true.
            let middle = middleContact.value
            let ring = ringContact.value
            let middleFallback = max(0, middle - max(0, ring - 0.4))
            strength = max(primaryStrength, middleFallback)
            middleFallbackWon = middleFallback > primaryStrength

            // Floor release at 0.30 so a naturally relaxed middle finger
            // (~0.20 raw) clearly drops below release between toggles.
            let fallbackActivate = max(0.30, GestureDefaults.menuToggleActivateThreshold - 0.08)
            let fallbackRelease  = max(0.30, GestureDefaults.menuToggleReleaseThreshold  - 0.06)
            thresholds = (
                activate: min(primaryThresholds.activate, fallbackActivate),
                // Use max() for release so the *higher* (more conservative)
                // threshold wins — a lower release floor is what causes
                // `state.isActive` to latch because the relaxed hand stays
                // above it.
                release:  max(primaryThresholds.release,  fallbackRelease)
            )
        }

        // A wrist tap is read from both hands, so it needs both to fire. The
        // finger poses, and Wrist Tap's middle-finger fallback, need the right.
        let handIsTracked = context.rightHand.isTracked
            && (!mode.requiresBothHands || middleFallbackWon || context.leftHand.isTracked)

        #if DEBUG
        debugFrameCounter += 1
        if debugFrameCounter >= 90, strength > 0.1 {
            debugFrameCounter = 0
            print("🎛️ MenuToggle[\(mode.displayName)] str=\(String(format: "%.2f", strength)) act=\(String(format: "%.2f", thresholds.activate)) rel=\(String(format: "%.2f", thresholds.release)) active=\(state.isActive) hold=\(String(format: "%.2f", state.holdTimer)) cd=\(String(format: "%.2f", state.cooldown))")
        }
        #endif

        // Once the pose is reached it is held down to the release threshold, so
        // a noisy sample between the two does not restart the hold.
        let isHeld = state.isActive || state.isCandidate
        let isPosed = strength >= (isHeld ? thresholds.release : thresholds.activate)
        isClaimingPose = isPosed

        guard isPosed else {
            state.releasePose()
            return []
        }
        // A lost hand keeps its pose but cannot complete the gesture.
        guard !state.isActive, handIsTracked else { return [] }

        state.isCandidate = true
        if strength >= thresholds.activate { state.samplesAboveActivate += 1 }
        guard state.samplesAboveActivate >= Self.activationDebounceSamples else { return [] }
        state.holdTimer += context.deltaTime
        guard state.cooldown <= 0, state.holdTimer >= GestureDefaults.menuToggleHoldDuration else {
            return []
        }

        state.releasePose()
        state.isActive = true
        state.cooldown = GestureDefaults.menuToggleCooldown
        lastActivationHand = activationHand(for: mode, middleFallbackWon: middleFallbackWon)
        return [.toggleMenu]
    }

    private func updateContacts(context: GestureContext) {
        let right = context.rightHand
        let left = context.leftHand
        func isKnown(_ joint: SIMD3<Float>) -> Bool { simd_length_squared(joint) > 1e-6 }

        let lossGrace = state.isActive ? Self.firedGrace : Self.approachGrace
        // After firing, a hidden fingertip on a tracked hand is still curled:
        // it has to come back into view to open.
        let fingerGrace = state.isActive && right.isTracked ? Float.infinity : lossGrace
        let palmIsKnown = right.isTracked && isKnown(right.palmCenter)
        middleContact.update(
            palmIsKnown && isKnown(right.middleTip) ? right.middleFingerTouchingPalm() : nil,
            deltaTime: context.deltaTime, maximumAge: fingerGrace)
        ringContact.update(
            palmIsKnown && isKnown(right.ringTip) ? right.ringFingerTouchingPalm() : nil,
            deltaTime: context.deltaTime, maximumAge: fingerGrace)

        // Each direction on its own: the covered wrist can go missing while the
        // other pair of joints is still seen, far apart.
        let bothTracked = left.isTracked && right.isTracked
        leftTapsRightContact.update(
            bothTracked && isKnown(right.wristPosition) && isKnown(left.indexTip)
                ? right.wristTapStrength(otherHand: left) : nil,
            deltaTime: context.deltaTime, maximumAge: lossGrace)
        rightTapsLeftContact.update(
            bothTracked && isKnown(left.wristPosition) && isKnown(right.indexTip)
                ? left.wristTapStrength(otherHand: right) : nil,
            deltaTime: context.deltaTime, maximumAge: lossGrace)
    }

    private func activationHand(for mode: MenuToggleGestureMode, middleFallbackWon: Bool) -> GestureHandMode {
        guard mode == .wristTap, !middleFallbackWon else { return .right }
        // The hand doing the tapping, not the one whose wrist is touched.
        return leftTapsRightContact.value >= rightTapsLeftContact.value ? .left : .right
    }

    private func menuToggleStrength(for mode: MenuToggleGestureMode) -> Float {
        switch mode {
        case .middleAndRingToPalm:
            return min(middleContact.value, ringContact.value)
        case .wristTap:
            // Whichever wrist is being tapped by the other hand.
            return max(leftTapsRightContact.value, rightTapsLeftContact.value)
        case .middleOrRingToPalm:
            // Easy-open mode: either middle OR ring can open the menu, but only the
            // individually-dominant finger counts — sympathetic co-curl is ignored.
            let middle = middleContact.value
            let ring = ringContact.value
            let selectiveMiddle = max(0, middle - max(0, ring   - 0.4))
            let selectiveRing   = max(0, ring   - max(0, middle - 0.4))
            return max(selectiveMiddle, selectiveRing)
        }
    }

    private func menuToggleThresholds(for mode: MenuToggleGestureMode) -> (activate: Float, release: Float) {
        let baseActivate = GestureDefaults.menuToggleActivateThreshold
        let baseRelease = min(GestureDefaults.menuToggleReleaseThreshold, baseActivate - 0.05)

        switch mode {
        case .middleAndRingToPalm:
            return (activate: baseActivate, release: baseRelease)
        case .wristTap:
            // Wrist tap needs a higher threshold to avoid accidental triggers
            return (activate: min(0.90, baseActivate + 0.10), release: min(0.85, baseRelease + 0.10))
        case .middleOrRingToPalm:
            // Easy-open mode: activate with less curl for fast menu recovery.
            // Release floor must stay clearly above a relaxed-hand reading
            // (~0.20 on the raw touching-palm metric) so `state.isActive`
            // doesn't latch true and block subsequent toggles.
            return (activate: max(0.30, baseActivate - 0.12), release: max(0.25, baseRelease - 0.05))
        }
    }
}
