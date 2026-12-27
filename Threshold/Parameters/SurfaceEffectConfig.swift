import Foundation
import simd
import Synchronization

/// One more atmosphere on top of the scene's first, with its own values.
struct AtmosphereLayer: Codable, Equatable, Sendable, Identifiable {
    var id = UUID()
    /// May be a reference to one this device does not have. It is then kept, and not drawn.
    var effect: EmbeddedFormula
    var values: [Float] = []

    func value(at index: Int) -> Float {
        let standard = effect.params.first { $0.index == index }?.default ?? 0
        guard values.indices.contains(index), values[index].isFinite else { return standard }
        return values[index]
    }
    mutating func setValue(_ value: Float, at index: Int) {
        guard (0..<16).contains(index), value.isFinite else { return }
        while values.count <= index { values.append(self.value(at: values.count)) }
        values[index] = value
    }
}

/// Scene-owned shading written in Metal: the surface shader and the custom
/// atmosphere, each with its own parameter bank. A nil effect selects the
/// standard renderer; a nil atmosphere adds none. Both definitions travel
/// with the scene and compile into its shader together.
struct SurfaceEffectConfig: Codable, Equatable, Sendable {
    var effect: EmbeddedFormula? { didSet { effectReference = nil } }
    /// The surface effect this scene names when this device does not have it:
    /// `effect` is then nil, so the standard surface is drawn, and saving
    /// writes this reference back. Choosing any surface replaces it.
    private(set) var effectReference: FormulaReference?
    var parameterValues: [Float] = []
    var useSceneColors = true
    /// A custom atmosphere (`.threshfx` kind "atmosphere"), run per pixel
    /// after fog and glow.
    var atmosphere: EmbeddedFormula? { didSet { atmosphereReference = nil } }
    /// As `effectReference`, for the atmosphere: none is drawn meanwhile.
    private(set) var atmosphereReference: FormulaReference?
    var atmosphereValues: [Float] = []
    /// Atmospheres after the first, in order. The Verified Engine draws them all; the Standard Engine has room for one.
    var moreAtmospheres: [AtmosphereLayer] = []
    static let maximumAtmospheres = 8
    /// Every atmosphere of the scene's own, in the order they apply. Fog and glow come before them.
    var atmospheres: [AtmosphereLayer] {
        get { (atmosphereSlot.map { [AtmosphereLayer(id: Self.firstID, effect: $0, values: atmosphereValues)] } ?? []) + moreAtmospheres }
        set {
            let kept = newValue.prefix(Self.maximumAtmospheres)
            atmosphereSlot = kept.first?.effect
            atmosphereValues = kept.first?.values ?? []
            // The place, not the atmosphere, has the first one's id.
            moreAtmospheres = kept.dropFirst().map { layer in var next = layer; if next.id == Self.firstID { next.id = UUID() }; return next }
        }
    }
    static let firstID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    /// Count every step for an atmosphere that reads them (Iteration Glow), by
    /// not letting rays skip space the last frame found open. Slower; off, the
    /// glow is missing or patchy in empty space.
    var fullStepGlow = false

    static let standard = SurfaceEffectConfig()
    static func simple(ambient: Float = 0.16) -> Self {
        Self(effect: BundledSurfaceEffects.simple, parameterValues: [ambient], useSceneColors: false)
    }

    init(effect: EmbeddedFormula? = nil, parameterValues: [Float] = [], useSceneColors: Bool = true) {
        self.effect = effect
        self.parameterValues = parameterValues
        self.useSceneColors = useSceneColors
    }

    enum CodingKeys: String, CodingKey { case effect, parameterValues, useSceneColors, atmosphere, atmosphereValues, moreAtmospheres, fullStepGlow }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedEffect = try c.decodeIfPresent(EmbeddedFormula.self, forKey: .effect)
        if let decodedEffect {
            guard decodedEffect.effectKind == .surface else {
                throw DecodingError.dataCorruptedError(forKey: .effect, in: c, debugDescription: "Expected a surface effect")
            }
            // A reference is kept beside the empty slot until it is resolved.
            if decodedEffect.isReference { effectReference = decodedEffect.reference } else { try decodedEffect.validate() }
        }
        effect = decodedEffect?.isReference == true ? nil : decodedEffect
        parameterValues = Array((try c.decodeIfPresent([Float].self, forKey: .parameterValues) ?? []).prefix(16))
        useSceneColors = try c.decodeIfPresent(Bool.self, forKey: .useSceneColors) ?? true
        let decodedAtmosphere = try c.decodeIfPresent(EmbeddedFormula.self, forKey: .atmosphere)
        if let decodedAtmosphere {
            guard decodedAtmosphere.effectKind == .atmosphere else {
                throw DecodingError.dataCorruptedError(forKey: .atmosphere, in: c, debugDescription: "Expected an atmosphere effect")
            }
            if decodedAtmosphere.isReference { atmosphereReference = decodedAtmosphere.reference } else { try decodedAtmosphere.validate() }
        }
        atmosphere = decodedAtmosphere?.isReference == true ? nil : decodedAtmosphere
        atmosphereValues = Array((try c.decodeIfPresent([Float].self, forKey: .atmosphereValues) ?? []).prefix(16))
        moreAtmospheres = Array((try c.decodeIfPresent([AtmosphereLayer].self, forKey: .moreAtmospheres) ?? []).prefix(Self.maximumAtmospheres - 1))
        for layer in moreAtmospheres {
            guard layer.effect.effectKind == .atmosphere else {
                throw DecodingError.dataCorruptedError(forKey: .moreAtmospheres, in: c, debugDescription: "Expected an atmosphere effect")
            }
            if !layer.effect.isReference { try layer.effect.validate() }
        }
        fullStepGlow = try c.decodeIfPresent(Bool.self, forKey: .fullStepGlow) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(effect ?? effectReference.map(EmbeddedFormula.init(reference:)), forKey: .effect)
        try c.encode(parameterValues, forKey: .parameterValues)
        try c.encode(useSceneColors, forKey: .useSceneColors)
        let writtenAtmosphere = atmosphere ?? atmosphereReference.map(EmbeddedFormula.init(reference:))
        try c.encodeIfPresent(writtenAtmosphere, forKey: .atmosphere)
        if writtenAtmosphere != nil { try c.encode(atmosphereValues, forKey: .atmosphereValues) }
        if !moreAtmospheres.isEmpty { try c.encode(moreAtmospheres, forKey: .moreAtmospheres) }
        if fullStepGlow { try c.encode(true, forKey: .fullStepGlow) }
    }

    /// What the surface slot holds, resolved or not, for the code that links
    /// and stores scenes; drawing reads `effect`.
    var effectSlot: EmbeddedFormula? {
        get { effect ?? effectReference.map(EmbeddedFormula.init(reference:)) }
        set {
            if let newValue, newValue.isReference { effect = nil; effectReference = newValue.reference }
            else { effect = newValue }
        }
    }
    var atmosphereSlot: EmbeddedFormula? {
        get { atmosphere ?? atmosphereReference.map(EmbeddedFormula.init(reference:)) }
        set {
            if let newValue, newValue.isReference { atmosphere = nil; atmosphereReference = newValue.reference }
            else { atmosphere = newValue }
        }
    }

    /// Only byte-identical bundled source uses the static shader fast path.
    var customEffect: EmbeddedFormula? {
        guard let effect, effect.sourceHash != BundledSurfaceEffects.simple.sourceHash else { return nil }
        return effect
    }
    /// A built-in atmosphere (byte-identical bundled source) runs from the
    /// scene shader itself; anything else is compiled in.
    var customAtmosphere: EmbeddedFormula? {
        guard let atmosphere, atmosphere.sourceHash != BundledAtmosphereEffects.iterationGlow.sourceHash else { return nil }
        return atmosphere
    }
    /// The atmosphere's source uses `AtmosphereInput.steps`.
    var atmosphereReadsSteps: Bool { atmosphere?.metalSource.contains(".steps") == true }
    /// Something here has to be compiled into the scene's shader.
    var needsCustomLibrary: Bool { customEffect != nil || customAtmosphere != nil }
    var shaderKey: String {
        (customEffect?.sourceHash ?? "0") + (customAtmosphere.map { "+a" + $0.sourceHash } ?? "")
    }

    func atmosphereValue(at index: Int) -> Float {
        let descriptor = atmosphere?.params.first { $0.index == index }
        let value = atmosphereValues.indices.contains(index) ? atmosphereValues[index] : descriptor?.default ?? 0
        return value.isFinite ? value : descriptor?.default ?? 0
    }
    mutating func setAtmosphereValue(_ value: Float, at index: Int) {
        guard (0..<16).contains(index), value.isFinite else { return }
        while atmosphereValues.count <= index { atmosphereValues.append(atmosphereValue(at: atmosphereValues.count)) }
        atmosphereValues[index] = value
    }
    /// Puts a new version of an atmosphere where the scene has it, keeping the values of parameters it still has, or adds it.
    mutating func use(_ next: EmbeddedFormula) {
        if let place = atmospheres.firstIndex(where: { $0.effect.id == next.id }) {
            let old = atmospheres[place]
            var layer = AtmosphereLayer(id: old.id, effect: next)
            for param in next.params where old.effect.params.contains(where: { $0.index == param.index }) { layer.setValue(old.value(at: param.index), at: param.index) }
            atmospheres[place] = layer
        } else if atmospheres.count < Self.maximumAtmospheres { atmospheres.append(AtmosphereLayer(effect: next)) }
        else { atmospheres[atmospheres.count - 1] = AtmosphereLayer(effect: next) }
    }
    /// Swaps in an atmosphere, keeping values of parameters the new one still has.
    mutating func setAtmosphere(_ next: EmbeddedFormula?) {
        let kept = (0..<16).map { atmosphereValue(at: $0) }
        let sameID = atmosphere?.id == next?.id
        atmosphere = next
        atmosphereValues = []
        guard sameID, let next else { return }
        for param in next.params where kept.indices.contains(param.index) {
            setAtmosphereValue(kept[param.index], at: param.index)
        }
    }
    var atmosphereUniforms: AtmosphereEffectUniforms {
        var fp = FormulaParams()
        for index in 0..<16 { FormulaCatalog.setParam(&fp, index: index, value: atmosphereValue(at: index)) }
        var uniforms = AtmosphereEffectUniforms()
        uniforms.parameters = fp
        uniforms.mode = atmosphere == nil ? 0 : (customAtmosphere == nil ? 1 : 2)
        uniforms.fullSteps = fullStepGlow && atmosphereReadsSteps ? 1 : 0
        uniforms.readsSteps = atmosphereReadsSteps ? 1 : 0
        return uniforms
    }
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
    /// Sets every parameter to the preset's look: its value, or the
    /// parameter's default where the preset names none.
    mutating func apply(_ preset: EffectPreset) {
        guard let effect else { return }
        let count = (effect.params.map(\.index).max() ?? -1) + 1
        parameterValues = (0..<min(count, 16)).map { index in
            effect.params.first { $0.index == index }.map(preset.value(for:)) ?? 0
        }
        if let colors = preset.useSceneColors { useSceneColors = colors }
    }
    /// The controls show exactly this preset's look.
    func matches(_ preset: EffectPreset) -> Bool {
        guard let effect else { return false }
        if let colors = preset.useSceneColors, colors != useSceneColors { return false }
        return effect.params.allSatisfy { parameter in
            let wanted = preset.value(for: parameter)
            return abs(value(at: parameter.index) - wanted) <= 1e-4 * max(1, abs(wanted))
        }
    }
    /// The first preset of the effect the controls show, if any.
    var currentPreset: EffectPreset? { effect?.presets?.first(where: matches) }
    var uniforms: SurfaceEffectUniforms {
        var fp = FormulaParams()
        for index in 0..<16 { FormulaCatalog.setParam(&fp, index: index, value: value(at: index)) }
        var uniforms = SurfaceEffectUniforms()
        uniforms.parameters = fp
        uniforms.mode = effect == nil ? 0 : (customEffect == nil ? 1 : 2)
        uniforms.useSceneColors = useSceneColors ? 1 : 0
        let needs = effect.map(SurfaceLightingNeeds.of) ?? SurfaceLightingNeeds()
        uniforms.shadows = needs.shadows ? 1 : 0
        uniforms.sunDirection = needs.sunDirection ?? .zero
        return uniforms
    }
}

/// What a surface effect asks the renderer for, declared in its source:
/// `// @shadows` marches spot and sun shadows into SurfaceInput, and
/// `// @sun x y z` sets the sun those shadows face.
struct SurfaceLightingNeeds: Equatable, Sendable {
    var shadows = false
    var sunDirection: SIMD3<Float>?

    private static let cache = Mutex<[String: SurfaceLightingNeeds]>([:])

    static func of(_ effect: EmbeddedFormula) -> SurfaceLightingNeeds {
        let key = effect.sourceHash
        if let cached = cache.withLock({ $0[key] }) { return cached }
        var needs = SurfaceLightingNeeds()
        for line in effect.metalSource.split(separator: "\n") {
            let words = line.trimmingCharacters(in: .whitespaces).split(separator: " ")
            guard words.count >= 2, words[0] == "//" else { continue }
            if words[1] == "@shadows" { needs.shadows = true }
            if words[1] == "@sun", words.count >= 5,
               let x = Float(words[2]), let y = Float(words[3]), let z = Float(words[4]) {
                needs.sunDirection = SIMD3(x, y, z)
            }
        }
        cache.withLock { $0[key] = needs }
        return needs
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

    /// Polished metal. Unlike Simple it is not precompiled into the scene
    /// shader: choosing it compiles like a library effect.
    static let metallic = EmbeddedFormula(
        schemaVersion: 2, kind: .surface, id: "threshold.surface.metallic", name: "Metallic",
        category: "Surface Effects",
        formulaDescription: "Polished metal: sharp highlights from the spotlight and sun, and a studio reflection that sharpens as Roughness drops. Use Scene Colors tints the metal with the scene's palette.",
        functionStem: "Metallic", metalSource: metallicSource,
        params: FormulaPragmaParser.parse(metallicSource).params,
        presets: metallicPresets)

    /// Metallic's looks, also written in its example `.threshfx`. A parameter
    /// a preset leaves out is at its default.
    static let metallicPresets: [EffectPreset] = [
        EffectPreset("Polished Steel", useSceneColors: false),
        EffectPreset("Chrome", [
            "Roughness": 0.08, "Tint Red": 0.95, "Tint Green": 0.95, "Tint Blue": 0.96,
            "Studio Contrast": 0.92, "Horizon Light": 1.3], useSceneColors: false),
        EffectPreset("Brushed Steel", [
            "Roughness": 0.5, "Tint Red": 0.66, "Tint Green": 0.68, "Tint Blue": 0.72,
            "Studio Contrast": 0.7, "Overhead Light": 1.3, "Key Light": 1.3], useSceneColors: false),
        EffectPreset("Gold", [
            "Roughness": 0.18, "Tint Red": 1.0, "Tint Green": 0.72, "Tint Blue": 0.27,
            "Light Warmth": 0.35], useSceneColors: false),
        EffectPreset("Copper", [
            "Roughness": 0.26, "Tint Red": 0.95, "Tint Green": 0.5, "Tint Blue": 0.34,
            "Light Warmth": 0.25, "Rim Light": 1.3], useSceneColors: false),
        EffectPreset("Black Chrome", [
            "Roughness": 0.12, "Tint Red": 0.2, "Tint Green": 0.21, "Tint Blue": 0.24,
            "Studio Contrast": 1.0, "Rim Light": 1.8, "Key Light": 1.4, "Horizon Light": 1.6,
            "Light Warmth": -0.3], useSceneColors: false),
        EffectPreset("Lacquer", [
            "Metalness": 0.0, "Roughness": 0.1, "Ambient Fill": 0.18,
            "Tint Red": 0.62, "Tint Green": 0.03, "Tint Blue": 0.05, "Reflection": 1.4], useSceneColors: false),
        EffectPreset("Scene Colors", ["Roughness": 0.2], useSceneColors: true),
    ]

    /// Built-in effects listed after Standard and Simple, before the library's.
    static let listed = [metallic]

    static let metallicSource = """
    // Polished metal: the scene's spotlight mirrored as a soft light, the sun as a
    // tight highlight (Scene Lights place, size and tint both), plus a dark
    // studio to mirror: bright softboxes against near-black walls, a thin horizon
    // light and a dim warm floor. The light and dark contrast is what reads as
    // metal. Roughness spreads the highlights and blurs the studio.
    // @shadows
    // @section "Material"
    // @group "Finish" pad x=1 y=0 gradient=metal
    // @param 0 "Metalness" default=1 min=0 max=1 step=0.01
    // @param 1 "Roughness" default=0.22 min=0.05 max=1 step=0.01
    // @param 2 "Reflection" default=1 min=0 max=2 step=0.01
    // @param 3 "Ambient Fill" default=0.08 min=0 max=1 step=0.01
    // @group "Tint" color r=4 g=5 b=6 scene-colors
    // @param 4 "Tint Red" default=0.82 min=0 max=1 step=0.01 group=tint
    // @param 5 "Tint Green" default=0.84 min=0 max=1 step=0.01 group=tint
    // @param 6 "Tint Blue" default=0.88 min=0 max=1 step=0.01 group=tint
    // @section "Studio Lights"
    // @group "Key and Rim" pad x=8 y=9 gradient=dark-light
    // @param 7 "Overhead Light" default=1 min=0 max=2 step=0.01
    // @param 8 "Key Light" default=1 min=0 max=2 step=0.01
    // @param 9 "Rim Light" default=1 min=0 max=2 step=0.01
    // @param 10 "Horizon Light" default=1 min=0 max=2 step=0.01
    // @section "Studio"
    // @group "Mood" pad x=12 y=13 gradient=warm-cool
    // @param 11 "Studio Rotation" default=0 min=-180 max=180 step=0.5
    // @param 12 "Light Warmth" default=0 min=-1 max=1 step=0.01
    // @param 13 "Studio Contrast" default=0.85 min=0 max=1 step=0.01
    // @param 15 "Studio Follows Camera" default=0 min=0 max=1 step=1 bool
    // @section "Scene Lights"
    // @param 14 "Spot and Sun" default=1 min=0 max=2 step=0.01
    FORCE_INLINE float3 Surface_Metallic_Room(float3 direction, float roughness, FormulaParams fp) {
        // Studio Rotation turns the lights around the surface.
        float angle = fp.params[11] * 0.01745329f;
        float c = cos(angle), s = sin(angle);
        direction = float3(c * direction.x - s * direction.z, direction.y, s * direction.x + c * direction.z);
        float up = direction.y;
        float blur = mix(0.05f, 0.7f, roughness);
        // Unlit walls: a dim warm floor under a cool ceiling. Contrast darkens them.
        float3 walls = mix(float3(0.42f, 0.36f, 0.30f), mix(float3(0.30f, 0.33f, 0.38f),
                           float3(0.80f, 0.86f, 0.95f), saturate(up)), smoothstep(-blur, blur, up));
        walls *= mix(1.0f, 0.06f, saturate(fp.params[13]));
        // Softboxes: overhead, a cool key on the left and a warm rim on the right.
        // Blurring one dims its middle, as a rough surface would show it.
        float dim = 1.0f / (1.0f + 1.5f * roughness);
        float top = smoothstep(0.72f - blur, 0.72f + blur, up);
        float key = smoothstep(0.80f - blur, 0.80f + blur, dot(direction, float3(-0.768f, 0.256f, 0.587f)));
        float rim = smoothstep(0.88f - blur, 0.88f + blur, dot(direction, float3(0.873f, 0.218f, -0.436f)));
        float3 lights = (float3(1.9f, 2.0f, 2.1f) * top * max(fp.params[7], 0.0f)
                         + float3(1.5f, 1.6f, 1.75f) * key * max(fp.params[8], 0.0f)
                         + float3(1.7f, 1.35f, 1.0f) * rim * max(fp.params[9], 0.0f)) * dim;
        // The thin bright line that runs across polished metal.
        float width = 0.05f + 0.35f * roughness;
        lights += float3(1.0f, 0.92f, 0.8f) * (0.06f / width) * exp(-up * up / (width * width)) * max(fp.params[10], 0.0f);
        float warmth = clamp(fp.params[12], -1.0f, 1.0f);
        return walls + lights * (1.0f + warmth * float3(0.25f, 0.0f, -0.45f));
    }

    // One light's diffuse and specular (GGX, Schlick Fresnel), before shadowing.
    FORCE_INLINE float3 Surface_Metallic_Light(float3 normal, float3 view, float3 light,
                                              float3 diffuse, float3 f0, float alpha) {
        float nl = max(dot(normal, light), 0.0f);
        if (nl <= 0.0f) return float3(0.0f);
        float3 halfway = normalize(view + light);
        float nh = max(dot(normal, halfway), 0.0f);
        float nv = max(dot(normal, view), 1e-4f);
        float a2 = alpha * alpha;
        float d = nh * nh * (a2 - 1.0f) + 1.0f;
        // Capped so a mirror-smooth surface does not turn the highlight into a single white pixel.
        float distribution = min(a2 / (3.14159265f * d * d), 24.0f);
        float k = alpha * 0.5f;
        float visibility = 0.25f / (mix(nl, 1.0f, k) * mix(nv, 1.0f, k));
        float3 fresnel = f0 + (1.0f - f0) * powr(1.0f - max(dot(view, halfway), 0.0f), 5.0f);
        return (diffuse + fresnel * distribution * visibility) * nl;
    }

    FORCE_INLINE float3 Surface_Metallic(SurfaceInput input, FormulaParams fp) {
        float metalness = saturate(fp.params[0]);
        float roughness = clamp(fp.params[1], 0.05f, 1.0f);
        float alpha = roughness * roughness;
        float3 tint = saturate(float3(fp.params[4], fp.params[5], fp.params[6]));
        float3 albedo = input.useSceneColors ? input.baseColor : tint;
        float3 f0 = mix(float3(0.04f), albedo, metalness);
        float3 diffuse = albedo * (1.0f - metalness);

        // The scene hands over a normal and a sun shorter than 1; a mirror needs both at full length.
        float3 normal = input.normal * rsqrt(max(dot(input.normal, input.normal), 1e-30f));
        float3 sun = input.sunDirection * rsqrt(max(dot(input.sunDirection, input.sunDirection), 1e-12f));
        float3 view = input.viewDirection;
        float3 mirrored = reflect(-view, normal);
        float nv = max(dot(normal, view), 0.0f);
        float3 grazing = f0 + (max(float3(1.0f - roughness), f0) - f0) * powr(1.0f - nv, 5.0f);

        // The spotlight. Scene Lights give it a tint and a size: with a size it is
        // mirrored as a soft disc as bright as a softbox, whatever its distance,
        // so polished metal shows it; at size 0 it is the pinpoint it used to be.
        float3 spotTint = 1.0f + clamp(input.lighting.spotWarmth, -1.0f, 1.0f) * float3(0.25f, 0.0f, -0.45f);
        float spot = input.lighting.lightIntensity * 0.25f / max(input.spotAttenuation, 1e-6f) * input.spotShadow;
        float spotSize = saturate(input.lighting.spotSize);
        float3 color;
        if (spotSize > 0.0f) {
            float facing = max(dot(normal, input.spotDirection), 0.0f);
            float edge = cos(0.04f + 0.5f * spotSize);
            float soften = mix(0.004f, 0.16f, roughness);
            float disc = smoothstep(edge - soften, edge + soften, dot(mirrored, input.spotDirection));
            color = diffuse * facing * spot
                  + grazing * disc * saturate(facing * 6.0f) * input.lighting.lightIntensity
                    * input.spotShadow * (1.7f / (1.0f + 1.5f * roughness));
        } else {
            color = Surface_Metallic_Light(normal, view, input.spotDirection, diffuse, f0, alpha) * spot;
        }
        color *= spotTint;
        color += Surface_Metallic_Light(normal, view, sun, diffuse, f0, alpha)
                 * 0.6f * input.sunShadow * max(input.lighting.sunStrength, 0.0f);
        color *= max(fp.params[14], 0.0f);

        // The room, seen in the surface: stronger at grazing angles, dimmer when
        // rough. Following the camera, it stays put as the view turns.
        float3 roomDirection = fp.params[15] > 0.5f
            ? float3(dot(mirrored, input.cameraRight), dot(mirrored, input.cameraUp), dot(mirrored, input.cameraBack))
            : mirrored;
        color += Surface_Metallic_Room(roomDirection, roughness, fp) * grazing * max(fp.params[2], 0.0f);
        color += diffuse * saturate(fp.params[3]);

        // Roll bright reflections off towards white instead of clipping each channel flat.
        float peak = max(color.r, max(color.g, color.b));
        if (peak > 0.7f) {
            float rolled = 0.7f + 0.3f * (1.0f - exp(-(peak - 0.7f) / 0.3f));
            color = mix(color * (rolled / peak), float3(rolled), 0.5f * (1.0f - rolled / peak));
        }
        return max(color, float3(0.0f));
    }
    """
}

/// Starting points for a custom atmosphere.
enum BundledAtmosphereEffects {
    static let heightFog = EmbeddedFormula(
        schemaVersion: 2, kind: .atmosphere, id: "threshold.atmosphere.heightFog", name: "Height Fog",
        category: "Atmospheres",
        formulaDescription: "Fog that pools below a height and thins above it.",
        functionStem: "HeightFog",
        metalSource: """
        // @param 0 "Height" default=0 min=-3 max=3 step=0.01
        // @param 1 "Falloff" default=1.5 min=0.1 max=8 step=0.01
        // @param 2 "Density" default=0.6 min=0 max=2 step=0.01
        // @group "Color" color r=3 g=4 b=5
        // @param 3 "Red" default=0.08 min=0 max=1 step=0.005
        // @param 4 "Green" default=0.08 min=0 max=1 step=0.005
        // @param 5 "Blue" default=0.08 min=0 max=1 step=0.005
        float3 Atmosphere_HeightFog(AtmosphereInput input, FormulaParams fp) {
            float distance = min(input.distance, 20.0f);
            // Average height along the ray, sampled at a few points.
            float amount = 0.0f;
            for (int i = 1; i <= 6; ++i) {
                float y = input.rayOrigin.y + input.rayDirection.y * distance * (float(i) / 6.0f);
                amount += exp(-max(y - fp.params[0], 0.0f) * fp.params[1]);
            }
            float fog = 1.0f - exp(-amount / 6.0f * distance * fp.params[2] * 0.25f);
            return mix(input.color, float3(fp.params[3], fp.params[4], fp.params[5]), saturate(fog));
        }
        """,
        params: [
            FormulaParamDescriptor(index: 0, name: "Height", default: 0, min: -3, max: 3, step: 0.01),
            FormulaParamDescriptor(index: 1, name: "Falloff", default: 1.5, min: 0.1, max: 8, step: 0.01),
            FormulaParamDescriptor(index: 2, name: "Density", default: 0.6, min: 0, max: 2, step: 0.01),
            FormulaParamDescriptor(index: 3, name: "Red", default: 0.08, min: 0, max: 1, step: 0.005),
            FormulaParamDescriptor(index: 4, name: "Green", default: 0.08, min: 0, max: 1, step: 0.005),
            FormulaParamDescriptor(index: 5, name: "Blue", default: 0.08, min: 0, max: 1, step: 0.005),
        ])

    static let depthTint = EmbeddedFormula(
        schemaVersion: 2, kind: .atmosphere, id: "threshold.atmosphere.depthTint", name: "Depth Tint",
        category: "Atmospheres",
        formulaDescription: "Shifts near surfaces towards one colour and far ones towards another.",
        functionStem: "DepthTint",
        metalSource: """
        // @group "Hues" pad x=0 y=1
        // @param 0 "Near Hue" default=0.08 min=0 max=1 step=0.005
        // @param 1 "Far Hue" default=0.6 min=0 max=1 step=0.005
        // @param 2 "Depth" default=4 min=0.2 max=20 step=0.05
        // @param 3 "Amount" default=0.35 min=0 max=1 step=0.01
        float3 depthTintHue(float h) {
            return saturate(abs(fmod(h * 6.0f + float3(0.0f, 4.0f, 2.0f), 6.0f) - 3.0f) - 1.0f);
        }
        float3 Atmosphere_DepthTint(AtmosphereInput input, FormulaParams fp) {
            if (!input.hit) return input.color;
            float t = saturate(input.distance / max(fp.params[2], 0.001f));
            float3 tint = mix(depthTintHue(fp.params[0]), depthTintHue(fp.params[1]), t);
            float luma = dot(input.color, float3(0.2126f, 0.7152f, 0.0722f));
            return mix(input.color, tint * luma * 1.6f, fp.params[3]);
        }
        """,
        params: [
            FormulaParamDescriptor(index: 0, name: "Near Hue", default: 0.08, min: 0, max: 1, step: 0.005),
            FormulaParamDescriptor(index: 1, name: "Far Hue", default: 0.6, min: 0, max: 1, step: 0.005),
            FormulaParamDescriptor(index: 2, name: "Depth", default: 4, min: 0.2, max: 20, step: 0.05),
            FormulaParamDescriptor(index: 3, name: "Amount", default: 0.35, min: 0, max: 1, step: 0.01),
        ])

    /// Iteration-count glow: a soft halo where rays took many steps (near and
    /// along surfaces) and a warm tint that grows with (steps / budget)².
    static let iterationGlow = EmbeddedFormula(
        schemaVersion: 2, kind: .atmosphere, id: iterationGlowID, name: "Iteration Glow",
        category: "Atmospheres",
        formulaDescription: "Glows where rays took many steps: a soft halo hugging edges and grazed surfaces, warming as the step count climbs.",
        functionStem: "IterationGlow",
        metalSource: """
        // @param 0 "Intensity" default=1.5 min=0 max=4 step=0.01
        // @param 1 "Falloff" default=1.5 min=0.5 max=8 step=0.05
        // @param 2 "Halo Red" default=0.45 min=0 max=1 step=0.01
        // @param 3 "Halo Green" default=0.75 min=0 max=1 step=0.01
        // @param 4 "Halo Blue" default=1 min=0 max=1 step=0.01
        // @param 5 "Warm Red" default=1 min=0 max=1 step=0.01
        // @param 6 "Warm Green" default=0.55 min=0 max=1 step=0.01
        // @param 7 "Warm Blue" default=0.2 min=0 max=1 step=0.01
        float3 Atmosphere_IterationGlow(AtmosphereInput input, FormulaParams fp) {
            float s = saturate(input.steps);
            // Halo: rises steeply only where the march crept (Falloff sharpens it).
            float halo = pow(s, fp.params[1]);
            // Warm tint: the classic (steps / maxSteps)².
            float warm = s * s;
            float3 haloColor = float3(fp.params[2], fp.params[3], fp.params[4]);
            float3 warmColor = float3(fp.params[5], fp.params[6], fp.params[7]);
            return input.color + fp.params[0] * (haloColor * halo + warmColor * warm * 0.6f);
        }
        """,
        params: [
            FormulaParamDescriptor(index: 0, name: "Intensity", default: 1.5, min: 0, max: 4, step: 0.01),
            FormulaParamDescriptor(index: 1, name: "Falloff", default: 1.5, min: 0.5, max: 8, step: 0.05),
            FormulaParamDescriptor(index: 2, name: "Halo Red", default: 0.45, min: 0, max: 1, step: 0.01),
            FormulaParamDescriptor(index: 3, name: "Halo Green", default: 0.75, min: 0, max: 1, step: 0.01),
            FormulaParamDescriptor(index: 4, name: "Halo Blue", default: 1, min: 0, max: 1, step: 0.01),
            FormulaParamDescriptor(index: 5, name: "Warm Red", default: 1, min: 0, max: 1, step: 0.01),
            FormulaParamDescriptor(index: 6, name: "Warm Green", default: 0.55, min: 0, max: 1, step: 0.01),
            FormulaParamDescriptor(index: 7, name: "Warm Blue", default: 0.2, min: 0, max: 1, step: 0.01),
        ])
    static let iterationGlowID = "threshold.atmosphere.iterationGlow"

    /// What `applyGlow` adds to every scene in ShaderMath.h, as an effect. The Verified Engine draws it only where it is added.
    static let surfaceHaze = EmbeddedFormula(
        schemaVersion: 2, kind: .atmosphere, id: "threshold.atmosphere.surfaceHaze", name: "Surface Haze",
        category: "Atmospheres",
        formulaDescription: "A faint light wherever rays pass close to a surface. The Standard Engine always adds it, by the Glow slider's value, so this one is for the Verified Engine.",
        functionStem: "SurfaceHaze",
        metalSource: """
        // @param 0 "Intensity" default=1 min=0 max=12 step=0.01
        // @group "Color" color r=1 g=2 b=3
        // @param 1 "Red" default=0.07 min=0 max=1 step=0.005
        // @param 2 "Green" default=0.11 min=0 max=1 step=0.005
        // @param 3 "Blue" default=0.2 min=0 max=1 step=0.005
        float3 Atmosphere_SurfaceHaze(AtmosphereInput input, FormulaParams fp) {
            float near = saturate(input.glow * fp.params[0]);
            return input.color + near * near * float3(fp.params[1], fp.params[2], fp.params[3]);
        }
        """,
        params: [
            FormulaParamDescriptor(index: 0, name: "Intensity", default: 1, min: 0, max: 12, step: 0.01),
            FormulaParamDescriptor(index: 1, name: "Red", default: 0.07, min: 0, max: 1, step: 0.005),
            FormulaParamDescriptor(index: 2, name: "Green", default: 0.11, min: 0, max: 1, step: 0.005),
            FormulaParamDescriptor(index: 3, name: "Blue", default: 0.2, min: 0, max: 1, step: 0.005),
        ])

    static let all = [heightFog, depthTint, iterationGlow, surfaceHaze]
}
