import Foundation

/// What a scene is made of, in the order the renderer evaluates it. Read from
/// the saved preset alone, so the library can show it before a scene loads.
struct SceneContentsSummary: Equatable {
    let formula: String
    let iterations: Int
    /// Enabled steps from top to bottom. A group is one entry.
    let transforms: [String]
    /// Transform evaluations on every distance sample, after skipped steps.
    let stepsPerSample: Int
    let musicMappingCount: Int
    let maxRaySteps: Int

    init(_ preset: FractalPreset) {
        formula = preset.embeddedFormula?.name ?? preset.fractalType.displayName
        iterations = preset.fractalIterations
        let ops = Self.warpOps(preset)
        transforms = Self.sequence(ops)
        stepsPerSample = SpaceWarpStackSimplifier.stepsPerSample(ops)
        let mappings = preset.audioReactiveConfig?.musicReactiveMappings
            ?? preset.sceneState?.audioReactive.musicReactiveMappings
            ?? preset.musicReactiveMappings
            ?? []
        musicMappingCount = mappings.filter(\.isEnabled).count
        maxRaySteps = preset.maxRaySteps
    }

    /// Both file lanes that can carry the stack.
    static func warpOps(_ preset: FractalPreset) -> [SpaceWarpOpValue] {
        preset.spaceWarpOps ?? preset.sceneState?.space.warpStack ?? []
    }

    static func sequence(_ ops: [SpaceWarpOpValue]) -> [String] {
        let enabled = ops.filter(\.isEffectivelyEnabled)
        var result: [String] = []
        var index = 0
        while index < enabled.count {
            let op = enabled[index]
            guard let group = op.groupID else {
                result.append(op.kind.displayName)
                index += 1
                continue
            }
            var names: [String] = []
            while index < enabled.count, enabled[index].groupID == group {
                names.append(enabled[index].kind.displayName)
                index += 1
            }
            result.append("(" + names.joined(separator: LocaleFormat.sequenceSeparator) + ") × \(op.effectiveGroupIterations)")
        }
        return result
    }

    /// Scenes with an enabled step of this kind, by name.
    static func sceneNames(using kind: SpaceWarpKind, in presets: [FractalPreset], limit: Int = 6) -> [String] {
        let names = presets.filter { preset in
            warpOps(preset).contains { $0.isEffectivelyEnabled && $0.type == kind.rawValue }
        }.map(\.name)
        return Array(Set(names).sorted { $0.localizedStandardCompare($1) == .orderedAscending }.prefix(limit))
    }
}
