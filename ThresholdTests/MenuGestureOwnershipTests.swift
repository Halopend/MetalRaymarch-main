//
//  MenuGestureOwnershipTests.swift
//  ThresholdTests
//
//  The explicit "Open Menu With" setting must be the only source of menu
//  open/close behavior. Older builds mapped per-finger tap to Toggle Menu too,
//  which made changing the selected menu gesture appear ineffective.
//

import Testing
@testable import Threshold

@Suite("Menu gesture ownership")
struct MenuGestureOwnershipTests {

    @Test("per-finger defaults do not toggle the menu")
    func perFingerDefaultsDoNotToggleMenu() {
        #expect(!GestureDefaults.perFingerTapLeftActions.contains(.toggleMenu))
        #expect(!GestureDefaults.perFingerTapRightActions.contains(.toggleMenu))
    }

    @Test("gesture configuration copies only when its version changes")
    func gestureConfigurationIsVersioned() {
        let settings = RenderSettings()
        let snapshot = settings.gestureConfigurationSnapshot(ifNewerThan: .max)
        #expect(snapshot != nil)
        guard let snapshot else { return }
        #expect(settings.gestureConfigurationSnapshot(ifNewerThan: snapshot.version) == nil)
        #expect(!snapshot.leftTapActions.contains(.toggleMenu))
        #expect(!snapshot.rightTapActions.contains(.toggleMenu))
    }

    @Test("dedicated recovery engine releases and retriggers")
    func dedicatedRecoveryEngineRetriggers() {
        let engine = MenuToggleGestureEngine()
        let configuration = GestureConfigurationSnapshot(
            version: 1,
            menuToggleEnabled: true,
            menuToggleMode: .middleAndRingToPalm,
            perFingerTapEnabled: false,
            leftTapActions: Array(repeating: .none, count: 5),
            rightTapActions: Array(repeating: .none, count: 5),
            tapActivateThreshold: 0.55,
            tapReleaseThreshold: 0.25,
            tapHoldDuration: 0.08,
            tapCooldown: 0.4
        )
        var touching = HandData.zero
        touching.isTracked = true
        touching.palmCenter = SIMD3<Float>(0, 1, 0)
        touching.middleTip = SIMD3<Float>(0, 1.01, 0)
        touching.ringTip = SIMD3<Float>(0.01, 1, 0)

        func process(_ hand: HandData) -> [GestureOperation] {
            engine.process(
                context: GestureContext(leftHand: .zero, rightHand: hand, deltaTime: 1),
                configuration: configuration
            )
        }

        #expect(process(touching).isEmpty) // debounce frame
        #expect(process(touching) == [.toggleMenu])
        #expect(engine.lastActivationHand == .right)
        #expect(process(.zero).isEmpty) // release and cooldown elapse
        #expect(process(touching).isEmpty)
        #expect(process(touching) == [.toggleMenu])
    }

    @Test("wrist mode middle-finger fallback reports the right hand")
    func wristModeFallbackReportsRightHand() {
        let engine = MenuToggleGestureEngine()
        let configuration = GestureConfigurationSnapshot(
            version: 1,
            menuToggleEnabled: true,
            menuToggleMode: .wristTap,
            perFingerTapEnabled: false,
            leftTapActions: Array(repeating: .none, count: 5),
            rightTapActions: Array(repeating: .none, count: 5),
            tapActivateThreshold: 0.55,
            tapReleaseThreshold: 0.25,
            tapHoldDuration: 0.08,
            tapCooldown: 0.4
        )
        var left = HandData.zero
        left.isTracked = true
        var right = HandData.zero
        right.isTracked = true
        right.palmCenter = SIMD3<Float>(0, 1, 0)
        right.middleTip = SIMD3<Float>(0, 1.01, 0)
        right.ringTip = SIMD3<Float>(0, 1.20, 0)
        let context = GestureContext(
            leftHand: left,
            rightHand: right,
            deltaTime: 1
        )

        #expect(engine.process(context: context, configuration: configuration).isEmpty)
        #expect(engine.process(context: context, configuration: configuration) == [.toggleMenu])
        #expect(engine.lastActivationHand == .right)
    }

    @Test("spatial shortcut reports the hand that actually opened it")
    func perFingerReportsActivationHand() {
        let engine = PerFingerTapGestureEngine()
        engine.isEnabled = true
        engine.leftHandActions = [
            .none, .none, .none, .openShapeMenu, .none,
        ]
        engine.rightHandActions = Array(repeating: .none, count: 5)
        engine.activateThreshold = 0.3
        engine.holdDuration = 0.08
        engine.cooldown = 0

        var left = HandData.zero
        left.isTracked = true
        left.palmCenter = SIMD3<Float>(0, 1, 0)
        left.ringTip = SIMD3<Float>(0.01, 1, 0)
        let context = GestureContext(
            leftHand: left,
            rightHand: .zero,
            deltaTime: 1
        )

        #expect(engine.process(context: context).isEmpty)
        #expect(engine.process(context: context) == [.openShapeMenu])
        #expect(engine.lastMenuActivationHand == .left)
    }

    @Test("default right-ring pose dispatches one menu command at 90 Hz")
    func defaultRightRingCollisionIsArbitrated() {
        let tapEngine = PerFingerTapGestureEngine()
        tapEngine.isEnabled = GestureDefaults.perFingerTapGestureEnabled
        tapEngine.leftHandActions = GestureDefaults.perFingerTapLeftActions
        tapEngine.rightHandActions = GestureDefaults.perFingerTapRightActions
        tapEngine.activateThreshold = GestureDefaults.perFingerTapActivateThreshold
        tapEngine.releaseThreshold = GestureDefaults.perFingerTapReleaseThreshold
        tapEngine.holdDuration = GestureDefaults.perFingerTapHoldDuration
        tapEngine.cooldown = GestureDefaults.perFingerTapCooldown

        let menuEngine = MenuToggleGestureEngine()
        let configuration = GestureConfigurationSnapshot(
            version: 1,
            menuToggleEnabled: GestureDefaults.menuToggleGestureEnabled,
            menuToggleMode: GestureDefaults.menuToggleGestureMode,
            perFingerTapEnabled: GestureDefaults.perFingerTapGestureEnabled,
            leftTapActions: GestureDefaults.perFingerTapLeftActions,
            rightTapActions: GestureDefaults.perFingerTapRightActions,
            tapActivateThreshold: GestureDefaults.perFingerTapActivateThreshold,
            tapReleaseThreshold: GestureDefaults.perFingerTapReleaseThreshold,
            tapHoldDuration: GestureDefaults.perFingerTapHoldDuration,
            tapCooldown: GestureDefaults.perFingerTapCooldown
        )

        var rightRingToPalm = HandData.zero
        rightRingToPalm.isTracked = true
        rightRingToPalm.palmCenter = SIMD3<Float>(0, 1, 0)
        rightRingToPalm.ringTip = SIMD3<Float>(0.01, 1, 0)
        let context = GestureContext(
            leftHand: .zero,
            rightHand: rightRingToPalm,
            deltaTime: 1 / 90
        )

        var rawCollisionWasObserved = false
        var emittedCommands: [AppCommand] = []
        for _ in 0..<12 {
            let tapOperations = tapEngine.process(context: context)
            let menuOperations = menuEngine.process(
                context: context,
                configuration: configuration
            )
            if tapOperations.contains(.openQuickToggles),
               menuOperations.contains(.toggleMenu) {
                rawCollisionWasObserved = true
            }
            emittedCommands += GestureCommandArbitration.commands(
                tapOperations: tapOperations,
                menuOperations: menuOperations,
                recoveryPoseClaimed: menuEngine.isClaimingPose
            )
        }

        #expect(rawCollisionWasObserved)
        #expect(emittedCommands == [.toggleRadialMenu])
    }

    @Test("recovery-menu ownership suppresses every same-frame tap shortcut")
    func recoveryMenuSuppressesAllTapCommands() {
        #expect(GestureCommandArbitration.commands(
            tapOperations: [
                .toggleAnimationPlayer,
                .openShapeMenu,
                .openRenderMenu,
                .openQuickToggles,
            ],
            menuOperations: [.toggleMenu],
            recoveryPoseClaimed: true
        ) == [.toggleRadialMenu])
    }

    @Test("held recovery pose cannot leak a later tap shortcut and rearms")
    func heldRecoveryPoseOwnsEveryFrameUntilRelease() {
        let tapEngine = PerFingerTapGestureEngine()
        tapEngine.isEnabled = true
        tapEngine.leftHandActions = GestureDefaults.perFingerTapLeftActions
        tapEngine.rightHandActions = GestureDefaults.perFingerTapRightActions
        tapEngine.activateThreshold = GestureDefaults.perFingerTapActivateThreshold
        tapEngine.releaseThreshold = GestureDefaults.perFingerTapReleaseThreshold
        // Deliberately diverge from the recovery hold so Open Shortcut would
        // otherwise leak several frames after Toggle Menu has already fired.
        tapEngine.holdDuration = 0.14
        tapEngine.cooldown = GestureDefaults.perFingerTapCooldown

        let menuEngine = MenuToggleGestureEngine()
        let configuration = GestureConfigurationSnapshot(
            version: 1,
            menuToggleEnabled: true,
            menuToggleMode: .middleOrRingToPalm,
            perFingerTapEnabled: true,
            leftTapActions: GestureDefaults.perFingerTapLeftActions,
            rightTapActions: GestureDefaults.perFingerTapRightActions,
            tapActivateThreshold: GestureDefaults.perFingerTapActivateThreshold,
            tapReleaseThreshold: GestureDefaults.perFingerTapReleaseThreshold,
            tapHoldDuration: 0.14,
            tapCooldown: GestureDefaults.perFingerTapCooldown
        )

        var held = HandData.zero
        held.isTracked = true
        held.palmCenter = SIMD3<Float>(0, 1, 0)
        held.ringTip = SIMD3<Float>(0.01, 1, 0)
        var released = held
        released.ringTip = SIMD3<Float>(0.20, 1, 0)

        var emittedCommands: [AppCommand] = []
        var didEmitRecoveryToggle = false
        var observedLateRawTap = false

        func process(_ hand: HandData) {
            let context = GestureContext(
                leftHand: .zero,
                rightHand: hand,
                deltaTime: 1 / 90
            )
            let tapOperations = tapEngine.process(context: context)
            let menuOperations = menuEngine.process(
                context: context,
                configuration: configuration
            )
            if didEmitRecoveryToggle,
               tapOperations.contains(.openQuickToggles) {
                observedLateRawTap = true
            }
            if menuOperations.contains(.toggleMenu) {
                didEmitRecoveryToggle = true
            }
            emittedCommands += GestureCommandArbitration.commands(
                tapOperations: tapOperations,
                menuOperations: menuOperations,
                recoveryPoseClaimed: menuEngine.isClaimingPose
            )
        }

        for _ in 0..<20 { process(held) }
        #expect(observedLateRawTap)
        #expect(emittedCommands == [.toggleRadialMenu])

        // Keep tracking while released so both engines' cooldowns elapse.
        for _ in 0..<45 { process(released) }
        for _ in 0..<20 { process(held) }
        #expect(emittedCommands == [.toggleRadialMenu, .toggleRadialMenu])
    }

    @Test("tap shortcut dispatches when recovery pose does not own it")
    func nonOverlappingTapStillDispatches() {
        #expect(GestureCommandArbitration.commands(
            tapOperations: [.openQuickToggles],
            menuOperations: [],
            recoveryPoseClaimed: false
        ) == [.selectRoute(.quickToggles)])
    }

    @Test("per-finger engine can never claim recovery-menu ownership")
    func perFingerCannotToggleMenu() {
        let engine = PerFingerTapGestureEngine()
        engine.leftHandActions = Array(repeating: .toggleMenu, count: 5)
        engine.holdDuration = 0.05
        engine.cooldown = 0

        var touching = HandData.zero
        touching.isTracked = true
        touching.palmCenter = SIMD3<Float>(0, 1, 0)
        touching.indexTip = SIMD3<Float>(0, 1.01, 0)

        let context = GestureContext(leftHand: touching, rightHand: .zero, deltaTime: 1)
        #expect(engine.process(context: context).isEmpty)
        #expect(engine.process(context: context).isEmpty)
    }

    // MARK: Tracking gaps

    private static func configuration(_ mode: MenuToggleGestureMode) -> GestureConfigurationSnapshot {
        GestureConfigurationSnapshot(
            version: 1,
            menuToggleEnabled: true,
            menuToggleMode: mode,
            perFingerTapEnabled: false,
            leftTapActions: Array(repeating: .none, count: 5),
            rightTapActions: Array(repeating: .none, count: 5),
            tapActivateThreshold: 0.55,
            tapReleaseThreshold: 0.25,
            tapHoldDuration: 0.08,
            tapCooldown: 0.4
        )
    }

    /// A tracked right hand whose middle fingertip is `distance` metres from
    /// the palm, or hidden from the cameras when nil.
    private static func rightHand(middle distance: Float?) -> HandData {
        var hand = HandData.zero
        hand.isTracked = true
        hand.palmCenter = SIMD3<Float>(0, 1, 0)
        hand.ringTip = SIMD3<Float>(0, 1.15, 0)
        hand.middleTip = distance.map { SIMD3<Float>(0, 1 + $0, 0) } ?? .zero
        return hand
    }

    private static func toggles(_ hands: [HandData], mode: MenuToggleGestureMode = .middleOrRingToPalm) -> Int {
        let engine = MenuToggleGestureEngine()
        return hands.reduce(0) { count, hand in
            count + engine.process(
                context: GestureContext(leftHand: .zero, rightHand: hand, deltaTime: 1 / 90),
                configuration: configuration(mode)
            ).count
        }
    }

    @Test("a fingertip hidden by the curl still opens the menu once")
    func hiddenFingertipStillFires() {
        let curled = Self.rightHand(middle: 0.05)
        let hidden = Self.rightHand(middle: nil)
        let hands = Array(repeating: curled, count: 3) + Array(repeating: hidden, count: 120)
            + Array(repeating: curled, count: 30)
        #expect(Self.toggles(hands) == 1)
    }

    @Test("a hand lost while the pose is held does not toggle again")
    func lostHandDoesNotRetoggle() {
        let curled = Self.rightHand(middle: 0.05)
        let hands = Array(repeating: curled, count: 30) + Array(repeating: HandData.zero, count: 45)
            + Array(repeating: curled, count: 60)
        #expect(Self.toggles(hands) == 1)
    }

    @Test("a hand lost before the hold completes does not fire")
    func lostHandDoesNotFire() {
        let hands = Array(repeating: Self.rightHand(middle: 0.05), count: 4)
            + Array(repeating: HandData.zero, count: 90)
        #expect(Self.toggles(hands) == 0)
    }

    @Test("noise between the two thresholds does not restart the hold")
    func noisySamplesDoNotRestartHold() {
        // 0.088 m reads about 0.35 and 0.093 m about 0.29: either side of the
        // 0.32 activation threshold, both above the 0.25 release.
        let hands = (0..<18).map { Self.rightHand(middle: $0.isMultiple(of: 3) ? 0.093 : 0.088) }
        #expect(Self.toggles(hands) == 1)
    }

    @Test("a relaxed hand never fires")
    func relaxedHandDoesNotFire() {
        #expect(Self.toggles(Array(repeating: Self.rightHand(middle: 0.10), count: 180)) == 0)
    }

    @Test("the middle finger recovers the menu in wrist mode with one hand in view")
    func wristFallbackNeedsOnlyRightHand() {
        #expect(Self.toggles(Array(repeating: Self.rightHand(middle: 0.05), count: 30), mode: .wristTap) == 1)
    }

    @Test("a wrist tap cannot finish after either hand is lost", arguments: [true, false])
    func wristTapNeedsBothHands(losesLeft: Bool) {
        var left = HandData.zero
        left.isTracked = true
        left.wristPosition = SIMD3<Float>(0.5, 1, 0)
        left.indexTip = SIMD3<Float>(0, 1, 0)
        var right = HandData.zero
        right.isTracked = true
        right.wristPosition = SIMD3<Float>(0, 1, 0)
        right.indexTip = SIMD3<Float>(1, 1, 0)

        func toggles(trackedFrames: Int) -> Int {
            let engine = MenuToggleGestureEngine()
            return (0..<30).reduce(0) { count, frame in
                let lost = frame >= trackedFrames
                return count + engine.process(
                    context: GestureContext(
                        leftHand: lost && losesLeft ? .zero : left,
                        rightHand: lost && !losesLeft ? .zero : right,
                        deltaTime: 1 / 90),
                    configuration: Self.configuration(.wristTap)
                ).count
            }
        }
        #expect(toggles(trackedFrames: 30) == 1)
        #expect(toggles(trackedFrames: 3) == 0)
    }
}
