import Foundation
import simd

/// Scene-owned surface shader and its independent parameter bank. A nil effect
/// selects the standard renderer. The full definition travels with the scene.
struct SurfaceEffectConfig: Codable, Equatable, Sendable {
    var effect: EmbeddedFormula?
    var parameterValues: [Float] = []
    var useSceneColors = true

    static let standard = SurfaceEffectConfig()
    static func simple(ambient: Float = 0.16) -> Self {
        Self(effect: BundledSurfaceEffects.simple, parameterValues: [ambient], useSceneColors: false)
    }

    init(effect: EmbeddedFormula? = nil, parameterValues: [Float] = [], useSceneColors: Bool = true) {
        self.effect = effect
        self.parameterValues = parameterValues
        self.useSceneColors = useSceneColors
    }

    enum CodingKeys: String, CodingKey { case effect, parameterValues, useSceneColors }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        effect = try c.decodeIfPresent(EmbeddedFormula.self, forKey: .effect)
        if let effect {
            guard effect.effectKind == .surface else {
                throw DecodingError.dataCorruptedError(forKey: .effect, in: c, debugDescription: "Expected a surface effect")
            }
            try effect.validate()
        }
        parameterValues = Array((try c.decodeIfPresent([Float].self, forKey: .parameterValues) ?? []).prefix(16))
        useSceneColors = try c.decodeIfPresent(Bool.self, forKey: .useSceneColors) ?? true
    }

    /// Only byte-identical bundled source uses the static shader fast path.
    var customEffect: EmbeddedFormula? {
        guard let effect, effect.sourceHash != BundledSurfaceEffects.simple.sourceHash else { return nil }
        return effect
    }
    var shaderKey: String { customEffect?.sourceHash ?? "0" }
    func value(at index: Int) -> Float {
        let descriptor = effect?.params.first { $0.index == index }
        let value = parameterValues.indices.contains(index) ? parameterValues[index] : descriptor?.default ?? 0
        return value.isFinite ? value : descriptor?.default ?? 0
    }
    mutating func setValue(_ value: Float, at index: Int) {
        guard (0..<16).contains(index), value.isFinite else { return }
        while parameterValues.count <= index { parameterValues.append(self.value(at: parameterValues.count)) }
        parameterValues[index] = value
    }
    var uniforms: SurfaceEffectUniforms {
        var fp = FormulaParams()
        for index in 0..<16 { FormulaCatalog.setParam(&fp, index: index, value: value(at: index)) }
        return SurfaceEffectUniforms(parameters: fp, mode: effect == nil ? 0 : (customEffect == nil ? 1 : 2), useSceneColors: useSceneColors ? 1 : 0)
    }
}

enum BundledSurfaceEffects {
    static let simple = EmbeddedFormula(
        schemaVersion: 2, kind: .surface, id: "threshold.surface.simple", name: "Simple",
        category: "Surface Effects", formulaDescription: "Fixed directional light, ambient fill, and the original height palette. Choose Scene Colors to use the current mapping instead.",
        functionStem: "Simple", metalSource: simpleSource,
        params: [FormulaParamDescriptor(index: 0, name: "Ambient Fill", default: 0.16, min: 0, max: 1, step: 0.01)])

    static let simpleSource = """
    // @param 0 "Ambient Fill" default=0.16 min=0 max=1 step=0.01
    FORCE_INLINE float3 Surface_Simple(SurfaceInput input, FormulaParams fp) {
        float ambient = saturate(fp.params[0]);
        float3 light = normalize(float3(-0.5f, 0.8f, 0.7f));
        float diffuse = max(0.0f, dot(input.normal, light));
        float3 palette = 0.53f + 0.38f * cos(6.2831853f *
            (0.57f + 0.22f * input.position.y + float3(0.0f, 0.33f, 0.67f)));
        float3 color = input.useSceneColors ? input.baseColor : palette;
        return sqrt(max(color * (ambient + diffuse * (1.0f - ambient)), float3(0.0f)));
    }
    """
}
