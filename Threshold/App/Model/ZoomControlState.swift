import Foundation

/// Authored values only. The advancing phase must never invalidate the controls
/// or become the starting phase of a saved scene.
struct ZoomControlState: Equatable {
    var motion = SceneMotionState()
    var stack: [SpaceWarpOpValue] = []
    var generation: UInt64 = 0
    var playing = false
    var editableKinds: Set<Int32>?

    init() {}

    init(_ settings: RenderSettings) {
        self = settings.withSceneTransaction {
            var state = Self()
            state.motion.infiniteZoomEnabled = settings.infiniteZoomEnabled
            state.motion.infiniteZoomRate = settings.infiniteZoomRate
            state.stack = settings.spaceWarpStack
            state.generation = settings.sceneLoadGeneration
            state.playing = settings.isAnimationPlaying
            state.editableKinds = settings.editableWarpKinds
            return state
        }
    }

    var leadingRepeat: SpaceWarpOpValue? {
        RenderSettings.leadingRepeatSlot(in: stack).map { stack[$0] }
    }

    var editableRepeatID: UUID? {
        guard !playing, let op = leadingRepeat,
              editableKinds?.contains(op.type) != false else { return nil }
        return op.id
    }

    var loopSeconds: Float? {
        guard let op = leadingRepeat, motion.infiniteZoomRate != 0 else { return nil }
        return logf(max(1.1, op.p1)) / abs(motion.infiniteZoomRate)
    }

    enum Setup: Equatable {
        case add
        case reuse(Int)
    }

    var hasReusableRepeat: Bool {
        [SpaceWarpKind.scaleRepeat, .spiralRepeat].contains { kind in
            if case .reuse = setup(for: kind) { return true }
            return false
        }
    }

    /// Never take an operation out of a repeat group or let a prepend truncate
    /// the user's last transform. Reusing a standalone repeat needs no free slot.
    func setup(for kind: SpaceWarpKind) -> Setup? {
        guard !playing, leadingRepeat == nil,
              kind == .scaleRepeat || kind == .spiralRepeat,
              editableKinds?.contains(kind.rawValue) != false else { return nil }
        if let slot = stack.firstIndex(where: { $0.kind == kind && $0.groupID == nil }) {
            guard stack[..<slot].allSatisfy({ editableKinds?.contains($0.type) != false }) else { return nil }
            return .reuse(slot)
        }
        return stack.packedSlotTotal < Int(kMaxSpaceWarpOps) ? .add : nil
    }
}

struct ZoomSetupUndo {
    let before: ZoomControlState
    let appliedStack: [SpaceWarpOpValue]
    let mappings: [MusicReactiveMapping]

    func matches(_ current: ZoomControlState) -> Bool {
        current.generation == before.generation && current.stack == appliedStack &&
            current.editableKinds == before.editableKinds
    }
}

extension ControlStateStore {
    func refreshZoomControls() {
        guard let settings = renderSettings else { return }
        let live = ZoomControlState(settings)
        if live != zoomControls { zoomControls = live }
        if let undo = zoomSetupUndo,
           !undo.matches(live) || undo.mappings != settings.musicReactiveMappings {
            zoomSetupUndo = nil
        }
    }

    // Resolve against the live scene. A scene change can arrive between a
    // button appearing, a drag beginning and the next control-store refresh.
    @discardableResult
    private func editZoom(_ expected: ZoomControlState, _ edit: (RenderSettings) -> Void) -> Bool {
        guard let settings = renderSettings else { return false }
        defer { refreshZoomControls() }
        return settings.withSceneTransaction {
            let current = ZoomControlState(settings)
            guard !current.playing, current.generation == expected.generation,
                  current.stack == expected.stack, current.editableKinds == expected.editableKinds else { return false }
            edit(settings)
            return true
        }
    }

    func setZoomEnabled(_ enabled: Bool, in scene: ZoomControlState) {
        editZoom(scene) { settings in
            if enabled && settings.infiniteZoomRate == 0 {
                settings.infiniteZoomRate = SceneMotionState().infiniteZoomRate
            }
            settings.infiniteZoomEnabled = enabled
        }
    }

    func setZoomRate(_ rate: Float, in scene: ZoomControlState) {
        guard rate.isFinite else { return }
        editZoom(scene) { $0.infiniteZoomRate = rate }
    }

    func zoomRepeatToReveal(in scene: ZoomControlState) -> UUID? {
        refreshZoomControls()
        guard let id = scene.editableRepeatID, zoomControls.generation == scene.generation,
              zoomControls.editableRepeatID == id else { return nil }
        return id
    }

    @discardableResult
    func startZoomLoop(_ kind: SpaceWarpKind, in scene: ZoomControlState) -> Bool {
        guard let setup = scene.setup(for: kind) else { return false }
        return editZoom(scene) { settings in
            let before = ZoomControlState(settings)
            var stack = before.stack
            var op: SpaceWarpOpValue
            switch setup {
            case .add:
                op = SpaceWarpOpValue(kind: kind)
            case .reuse(let index):
                op = stack.remove(at: index)
                op.isEnabled = true
                if SpaceWarpStackSimplifier.isSkipped(op) { op.strength = 1 }
            }
            stack.insert(op, at: 0)
            // Freeze the camera at its current target before changing drivers.
            settings.infiniteZoomEnabled = false
            replaceSpaceWarpStack(stack)
            if settings.infiniteZoomRate == 0 { settings.infiniteZoomRate = SceneMotionState().infiniteZoomRate }
            settings.infiniteZoomEnabled = true
            zoomSetupUndo = ZoomSetupUndo(before: before, appliedStack: stack,
                                          mappings: settings.musicReactiveMappings)
        }
    }

    /// Whether this session's setup can be taken back exactly as it was.
    func hasRecordedZoomSetup(in scene: ZoomControlState) -> Bool {
        zoomSetupUndo?.matches(scene) == true
    }

    /// Whether the leading repeat can be taken out again, so the other kind
    /// can be chosen. Always true while an editable repeat leads the stack,
    /// with or without a setup recorded this session.
    func canUndoZoomSetup(in scene: ZoomControlState) -> Bool {
        hasRecordedZoomSetup(in: scene) || scene.editableRepeatID != nil
    }

    func undoZoomSetup(in scene: ZoomControlState) {
        guard let undo = zoomSetupUndo, undo.matches(scene) else {
            // Nothing recorded (a loaded scene, or the stack was edited
            // since): take the leading repeat out and stop the zoom, which
            // brings back the choice between Scale and Spiral.
            guard let id = scene.editableRepeatID else { return }
            editZoom(scene) { settings in
                settings.infiniteZoomEnabled = false
                replaceSpaceWarpStack(scene.stack.filter { $0.id != id })
                zoomSetupUndo = nil
            }
            return
        }
        editZoom(scene) { settings in
            guard undo.mappings == settings.musicReactiveMappings else { return }
            settings.infiniteZoomEnabled = false
            replaceSpaceWarpStack(undo.before.stack)
            settings.infiniteZoomRate = undo.before.motion.infiniteZoomRate
            settings.infiniteZoomEnabled = undo.before.motion.infiniteZoomEnabled
            zoomSetupUndo = nil
        }
    }
}
