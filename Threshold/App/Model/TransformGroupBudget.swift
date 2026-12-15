import Foundation

/// One slider per loop the renderer actually runs. The first retained step
/// supplies the GPU group header, even when earlier children are disabled.
struct TransformGroupBudget: Identifiable {
    let id: UUID
    let name: String?
    let passes: Int
    let steps: Int
    let addsInput: Bool
    let isEditable: Bool
    let generation: UInt64

    var workPerSample: Int { steps * passes }

    static func active(in stack: [SpaceWarpOpValue], generation: UInt64,
                       editableKinds: Set<Int32>?) -> [Self] {
        var retained: [Int] = []
        SpaceWarpStackSimplifier.collectIndices(in: stack, enabledOnly: true, into: &retained)
        var groups: [Self] = []
        for index in retained {
            let first = stack[index]
            guard let id = first.groupID, groups.last?.id != id else { continue }
            let members = stack.filter { $0.groupID == id }
            let editable = members.allSatisfy {
                SpaceWarpKind(rawValue: $0.type) != nil && editableKinds?.contains($0.type) != false
            }
            groups.append(Self(
                id: id,
                name: editable ? members.first?.groupName : nil,
                passes: first.effectiveGroupIterations,
                steps: retained.count { stack[$0].groupID == id },
                addsInput: first.effectiveGroupMode == .mandelboxRecurrence,
                isEditable: editable,
                generation: generation
            ))
        }
        return groups
    }
}

extension ControlStateStore {
    var transformGroupBudgets: [TransformGroupBudget] {
        // Enable switches and identity values can change which groups run
        // without changing the structure of the authored stack.
        _ = spaceWarpPreviewRevision
        guard zoomControls.supportsTransforms else { return [] }
        return TransformGroupBudget.active(in: spaceWarpStack, generation: zoomControls.generation,
                                           editableKinds: zoomControls.editableKinds)
    }

    func setTransformGroupIterations(_ count: Int, for group: TransformGroupBudget) {
        guard let settings = renderSettings, group.isEditable else { return }
        settings.withSceneTransaction {
            // A drag may outlive its scene. Resolve the group against the live
            // stack so reorders and other edits made since the last refresh survive.
            let scene = ZoomControlState(settings)
            guard scene.generation == group.generation, scene.supportsTransforms,
                  TransformGroupBudget.active(in: scene.stack, generation: scene.generation,
                                              editableKinds: scene.editableKinds)
                    .contains(where: { $0.id == group.id && $0.isEditable }) else { return }
            var stack = scene.stack
            let passes = min(max(count, 1), Int(kMaxSpaceWarpGroupIterations))
            // Disabled children must agree when they are re-enabled later.
            for index in stack.indices where stack[index].groupID == group.id {
                stack[index].groupIterations = passes
            }
            if stack != scene.stack { replaceSpaceWarpStack(stack) }
        }
    }
}
