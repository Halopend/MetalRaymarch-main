//
//  SpaceWarpStackModel.swift
//  Threshold
//
//  The composable domain-transform ("Transformations") stack and its SINGLE SOURCE
//  OF TRUTH. Every transform is declared exactly once in `WarpCatalog` as a
//  `WarpDescriptor`; the UI, parameter seeding, and the CPU↔GPU bridge (Metal
//  function names) all derive from that one table. To add a transform you
//  touch four obvious spots and nothing else:
//    1. add a `SpaceWarpKind` case (raw value MUST match the GPU),
//    2. add its `WarpDescriptor` to `WarpCatalog.all`,
//    3. add the Metal `warp<Name>` (+ optional `warp<Name>DEScale`) function,
//    4. add the matching `applyWarpOp` / `warpOpDEScale` switch case in Shaders.metal.
//  Steps 3–4 are the only GPU-side edits; everything CPU-side flows from step 2.
//

import Foundation
import simd

/// English display text that also works as an identifier: a slider title that
/// keys a saved range override, a transform label, a scene tag stored in a
/// file, a render path compared in code. The identifier stays exactly as
/// written. Only what is shown goes through the catalog, so a translation can
/// never change it.
///
/// A value held in a variable is not extracted at build time. Its English text
/// is listed in `Localizable.xcstrings` as a manual key:
/// `Scripts/collect_display_keys.py` adds the ones it can find.
///
/// Declared here, not in its own file, because this file is also compiled into
/// the Quick Look and preview-render targets, which list their sources one by
/// one. There the lookup finds no catalog and returns the English text.
extension String {
    /// The catalog's text for this string, or the string itself when the
    /// catalog has no entry. A plain lookup: a percent sign or an asterisk in
    /// the text is shown as written, never read as a format or as Markdown.
    var localizedDisplay: String {
        Bundle.main.localizedString(forKey: self, value: self, table: nil)
    }
}

/// The built-in domain-warp catalog. Raw values MUST match the GPU `applyWarpOp`
/// switch + `warp<Name>` functions in Shaders.metal.
enum SpaceWarpKind: Int32, CaseIterable, Identifiable, Codable, Sendable {
    case twist = 0
    case bend = 1
    case mirror = 2
    case boxFold = 3
    case sphereFold = 4
    case inversion = 5
    case kaleidoscope = 6
    case ripple = 7
    // Radial / nested / self-similar family.
    case circle = 8        // 2D radial fold in the XZ plane
    case shells = 9        // concentric spherical shells — radial repetition
    case scaleRepeat = 10  // log-radial Droste — self-similar repetition at growing scales
    // Reflection-group family (Coxeter).
    case coxeter = 11      // [p,q] rank-3 reflection group fold — kaleidoscopic / polyhedral symmetry
    // Plane-fold family (Mandelbulber kaleidoscopic IFS).
    case planeFold = 12    // reflect across a plane aimed by a normal VECTOR — the kIFS mirror
    // Mandelbulber-lineage primitives (abs-sort / lattice / scale / offset fold).
    case mengerFold = 13   // abs + descending-sort fold — Menger-sponge octahedral prep
    case tiling = 14       // domain repeat — infinite identical cells (round-lattice)
    case scale = 15        // uniform domain scale (IFS glue; strength = factor, deScale = factor)
    case offsetFold = 16   // p ↦ |p + c| — mirror fold about an off-origin centre
    case mandelboxStep = 17 // one exact box-fold → sphere-fold → scale → +original-p recurrence
    case icosahedralCut = 18 // fixed {5,3} reflection chamber — named icosahedral space cut
    case compressionShells = 19 // alternating signed radial regions at proportional scales
    case rotate = 20       // rigid rotation about an aimed axis (strength = angle in degrees)
    case translate = 21    // rigid shift by an offset vector — a pivot for the ops around it
    case vortex = 22
    case spiralRepeat = 23
    case juliaStep = 24
    case pinchBulge = 25
    case helicalRepeat = 26
    case mandelbulbStep = 27 // one triplex-power step, zⁿ + original p (or a Julia constant)
    case ringWrap = 28     // a straight row bent into a ring of N copies
    case rotate4D = 29     // turn through the fourth dimension (stereographic, conformal)
    case mobius = 30       // slide and twist along an axis through a sphere (loxodromic Möbius map)
    // Bits 0...30 of FC_WARP_TYPE_MASK are now all used and bit 31 marks groups,
    // so the next kind needs a wider mask.

    var id: Int32 { rawValue }

    /// The single descriptor for this kind (all metadata + GPU bridge).
    var descriptor: WarpDescriptor { WarpCatalog.descriptor(for: self) }

    // Thin delegating accessors so call sites read `kind.displayName` etc.
    // Names and taglines read through the catalog. The descriptor keeps the
    // English text, which is the catalog key. Slider and toggle labels stay in
    // English here because they also key saved ranges; the views that show
    // them use `displayKey`.
    var displayName: String { descriptor.displayName.localizedDisplay }
    var icon: String { descriptor.icon }
    var amountLabel: String { descriptor.amountLabel }
    var usesAxis: Bool { descriptor.usesAxis }
    var axisLabel: String { descriptor.axisLabel }
    var axisRange: ClosedRange<Float> { descriptor.axisRange }
    var defaultStrength: Float { descriptor.defaultStrength }
    /// These operations interpolate with saturate(strength) in FractalCommon.h.
    /// The remaining strengths are factors, angles, powers or iteration counts.
    var mixesByStrength: Bool {
        switch self {
        case .mirror, .boxFold, .planeFold, .kaleidoscope, .coxeter, .icosahedralCut,
             .mengerFold, .offsetFold, .sphereFold, .inversion, .circle, .shells,
             .scaleRepeat, .tiling, .translate:
            return true
        case .twist, .bend, .ripple, .scale, .mandelboxStep, .compressionShells,
             .rotate, .vortex, .spiralRepeat, .juliaStep, .pinchBulge, .helicalRepeat,
             .mandelbulbStep, .ringWrap, .rotate4D, .mobius:
            return false
        }
    }

    var strengthRange: ClosedRange<Float> { descriptor.strengthRange }

    var strengthMinimum: Float? {
        switch self {
        case .twist, .bend, .ripple, .compressionShells: return 0
        case .ringWrap: return 0.05
        default: return nil
        }
    }

    func isDiscreteParameter(_ slot: Int) -> Bool {
        (self == .coxeter && slot <= 2) || (self == .kaleidoscope && slot == 1)
            || (self == .ringWrap && slot == 1)
    }

    /// Clamp the displayed value of older scenes without rewriting them on load.
    func sliderStrength(_ value: Float) -> Float {
        if let strengthMinimum { return max(strengthMinimum, value) }
        if mixesByStrength { return min(1, max(0, value)) }
        if self == .juliaStep { return min(16, max(0, value.rounded())) }
        return value
    }
    var params: [WarpParamSpec] { descriptor.params }
    /// Two params that are the ends of one range ("Min Radius"/"Max Radius",
    /// "Inner Radius"/"Outer Radius"), edited together on a range bar.
    var rangePair: (lower: WarpParamSpec, upper: WarpParamSpec, title: String)? {
        for low in params {
            guard let (rest, family, role) = FormulaRangeDetector.classify(low.label), role == .lower else { continue }
            if let high = params.first(where: { candidate in
                guard let other = FormulaRangeDetector.classify(candidate.label) else { return false }
                return other.role == .upper && other.family == family && other.rest.lowercased() == rest.lowercased()
            }) {
                return (low, high, rest.isEmpty ? low.label : rest)
            }
        }
        return nil
    }

    /// The axis is a direction (not an offset, size or point), edited by
    /// turning it about X, Y and Z on three rings.
    var axisIsDirection: Bool {
        usesAxis && descriptor.axisLabel == "Axis" && axisRange == -1.0...1.0
    }

    /// The Amount is a turn in degrees, edited on an angle ring.
    var amountIsAngle: Bool {
        switch self {
        case .rotate, .vortex, .spiralRepeat, .helicalRepeat: return true
        default: return amountLabel.contains("°")
        }
    }
    var toggle: WarpToggleSpec? { descriptor.toggle }
    var sourceAngle: WarpAngleSpec? { descriptor.sourceAngle }
    var tagline: String { descriptor.tagline.localizedDisplay }
    var family: WarpFamily { descriptor.family }

    /// Preserve the same units and iteration count in the editor and quick controls.
    var strengthFormat: ((Float) -> String)? {
        switch self {
        case .juliaStep: return { String(format: "%.0f", locale: .current, $0.rounded()) }
        case .vortex, .spiralRepeat, .helicalRepeat: return { String(format: "%.0f°", locale: .current, $0) }
        default: return nil
        }
    }

    /// Every field this transform can expose to audio, generated from the same
    /// descriptor that builds its editor. Adding a scalar parameter, an axis, or a
    /// source angle therefore automatically adds the matching audio assignment
    /// control — there is no second per-transform list to keep in sync.
    var musicFieldDescriptors: [SpaceWarpMusicFieldDescriptor] {
        Self.musicDescriptorsByKind[self]!
    }

    // Both access checks and range clamping read these descriptors on audio frames.
    private static let musicDescriptorsByKind = Dictionary(
        uniqueKeysWithValues: allCases.map { ($0, $0.makeMusicFieldDescriptors()) }
    )

    private func makeMusicFieldDescriptors() -> [SpaceWarpMusicFieldDescriptor] {
        var fields = [
            SpaceWarpMusicFieldDescriptor(
                field: .strength,
                label: amountLabel,
                icon: icon,
                range: strengthRange
            )
        ]

        for parameter in params {
            fields.append(
                SpaceWarpMusicFieldDescriptor(
                    field: parameter.field,
                    label: parameter.label,
                    icon: parameter.icon,
                    range: parameter.range
                )
            )
        }

        if usesAxis {
            fields += [
                SpaceWarpMusicFieldDescriptor(field: .axisX, label: "\(axisLabel) X", icon: "arrow.left.and.right", range: axisRange),
                SpaceWarpMusicFieldDescriptor(field: .axisY, label: "\(axisLabel) Y", icon: "arrow.up.and.down", range: axisRange),
                SpaceWarpMusicFieldDescriptor(field: .axisZ, label: "\(axisLabel) Z", icon: "arrow.up.left.and.arrow.down.right", range: axisRange)
            ]
        } else if let sourceAngle {
            fields.append(
                SpaceWarpMusicFieldDescriptor(
                    field: .axisZ,
                    label: sourceAngle.label,
                    icon: sourceAngle.icon,
                    range: sourceAngle.range
                )
            )
        }

        // `WarpToggleSpec` is intentionally not included: it represents a binary
        // mode, whereas music mappings produce continuous additive offsets.

        return fields
    }

    /// The fields of this transform that make sense to music-drive. Kept as a
    /// convenience projection for existing callers; `musicFieldDescriptors` is the
    /// source of truth for the field's label, icon, and valid range.
    var musicFields: [SpaceWarpField] {
        musicFieldDescriptors.map(\.field)
    }

    func musicFieldDescriptor(_ field: SpaceWarpField) -> SpaceWarpMusicFieldDescriptor? {
        musicFieldDescriptors.first(where: { $0.field == field })
    }

    /// Human label for one music-drivable field, using this transform's own naming
    /// (e.g. `.strength` → "Twist", `.param1` → "Fold Limit", `.axisX` → "Offset X").
    func musicFieldLabel(_ field: SpaceWarpField) -> String {
        (musicFieldDescriptor(field)?.label ?? field.displayName).localizedDisplay
    }

    /// Valid range for a music-driven field (used to clamp the audio-folded value).
    func range(for field: SpaceWarpField) -> ClosedRange<Float> {
        if let descriptor = musicFieldDescriptor(field) { return descriptor.range }
        switch field {
        case .axisX, .axisY, .axisZ:
            return -1...1
        case .strength, .param1, .param2, .param3:
            return 0...1
        }
    }

    /// One-line readable math for the "Under the hood" panel — what the GPU actually
    /// computes for this transform (p = sample point, op fields as labelled in the UI).
    var formula: String {
        switch self {
        case .twist:        return "p ↦ rotate p about axis by θ = ±1.5 · strength · (p·axis)"
        case .bend:         return "p ↦ bow p around axis by angle ∝ strength · |p⊥|"
        case .mirror:       return "p ↦ mix(p, |p|, strength · fold)   — fold into the positive octant, per axis"
        case .boxFold:      return "p ↦ clamp(p, −L, L)·2 − p,  L = limit · (x, y, z)   — Mandelbox box fold (Hall of Mirrors → triangle-wave mirror tiling, cells 2L wide)"
        case .sphereFold:   return "if |p|<min: p·(max/min)²;  elif |p|<max: p·(max/|p|)²   — inflate the inner region"
        case .inversion:    return "p ↦ c + (p − c) · clamp(R² / |p − c|², 0.05, 20)   — turn space inside-out through a sphere centred at c"
        case .kaleidoscope: return "fold the angle around the axis toward a wedge of width 2π / segments centred on Rotation"
        case .ripple:       return "p ↦ p + axis · strength · sin((p·axis) · frequency + phase)"
        case .circle:       return "sphere fold confined to the plane across the axis (inner/outer radius)"
        case .shells:       return "r = |p| − o,  o = offset · d. At full strength the new radius is |r − d·round(r/d)|"
        case .scaleRepeat:  return "k = ⌊log_s(|p| / R) − φ⌋,  p ↦ p ÷ s^(k + φ)   — shrink p into the kept band R ≤ |p| < R·s; the band reappears ×s in every ring, and φ grows the copies through one ring and loops"
        case .coxeter:      return "rotate by −α, fold into the {p,q} or {p,q,r} chamber, rotate back by α, then blend by Mirror"
        case .planeFold:    return "if p·n < d:  p −= 2 (p·n − d) · n · strength   — reflect when behind the plane"
        case .mengerFold:   return "p ↦ abs(p), then sort so |x|≥|y|≥|z|   — fold + permute into one octant (Menger prep)"
        case .tiling:       return "p ↦ p − s · round(p / s),  s = size · cell   — wrap into an infinite lattice, per axis (cell 0 = no repeat); Mirror Cells flips every other cell"
        case .scale:        return "p ↦ p · scale   — uniform domain scale (DE ÷ scale); the fold→scale IFS step"
        case .offsetFold:   return "p ↦ mix(p, |p + c|, strength)   — mirror fold about an off-origin centre c"
        case .mandelboxStep:return "z ↦ scale · sphereFold(boxFold(z)) + p₀   — one Mandelbox recurrence step (sphere fold between Min Radius and Fixed Radius)"
        case .icosahedralCut:return "rotate by −α, fold into the {5,3} icosahedral chamber, rotate back by α, then blend by Cut"
        case .rotate:       return "p ↦ p cos θ + (axis × p) sin θ + axis (axis·p)(1 − cos θ)   — turn space by θ about the axis"
        case .translate:    return "p ↦ p + offset · amount   — shift space; pair two to pivot the ops between them"
        case .vortex:       return "θ = Turn · (1 − smoothstep(0, Radius, |p|)). Rotate p about the axis by θ."
        case .spiralRepeat: return "k = ⌊logₛ(|p| / Initial Radius) − Phase⌋ + Phase. Rotate p by k · Turn, then multiply by s⁻ᵏ."
        case .juliaStep:    return "(x, y) ↦ (x² − y² + Real, 2xy + Imaginary). Keep z fixed. Stop when the XY radius exceeds 4."
        case .pinchBulge:   return "q = p − Centre, t = max(0, 1 − |q| / Radius). Map p to p − Amount · t² · q."
        case .mandelbulbStep: return "z ↦ zⁿ + p₀: radius rⁿ, both angles × n (Julia: + C instead of p₀). Points past the Bailout radius stay put."
        case .helicalRepeat: return "k = ⌊y / Rise + ½⌋. Subtract k · Rise from y, turn by −k · Turn about Y, then subtract Orbit Radius from x."
        case .ringWrap:     return "ρ, φ = distance from the axis and angle around it,  α = 2π / Copies. Map to (ρ − R, height, R · (φ − α·round(φ/α)))."
        case .rotate4D:     return "y = p / R,  c, s = cos, sin of θ/2,  h = y·axis. y ↦ (y − axis · (2hs² + (|y|² − 1)sc)) / |c·axis − s·y|²   — a hypersphere turned by θ, seen in 3D"
        case .mobius:       return "y = p / R turned by Twist about the axis,  a = Shift · axis. y ↦ ((1 + 2a·y + |y|²)·a + (1 − |a|²)·y) / (1 + 2a·y + |a|²|y|²)   — the sphere of radius R maps onto itself"
        case .compressionShells:
            return "cᵢ = R·{1−1/√2, φ⁻², φ⁻¹, 1},  f = Flat Core,  bᵢ = 1−smoothstep(f,1,|r−cᵢ|/(wcᵢ)),  r′ = max(10⁻⁵, r + s(1−f)/1.5 · Σ(−1)ⁱwcᵢbᵢ)"
        }
    }
}

/// Which field of a stack op the music layer drives. Music bindings default to
/// `.strength` (the only field bindable before this existed), so old scenes decode
/// unchanged. `param1`/`param2` map to the op's two scalar slots; `axisX/Y/Z` to the
/// direction/offset vector.
enum SpaceWarpField: String, Codable, CaseIterable, Hashable, Sendable {
    case strength, param1, param2, axisX, axisY, axisZ
    /// A third scalar, for a kind whose axis is a direction.
    case param3

    var displayName: String {
        switch self {
        case .strength: return "Strength"
        case .param1:   return "Param 1"
        case .param2:   return "Param 2"
        case .param3:   return "Param 3"
        case .axisX:    return "Axis X"
        case .axisY:    return "Axis Y"
        case .axisZ:    return "Axis Z"
        }
    }
}

/// Identifies one music-driven field of one stack slot (the key the audio engine
/// publishes offsets under, folded into the live op at snapshot time).
struct SpaceWarpFieldKey: Hashable, Sendable {
    let slot: Int
    let field: SpaceWarpField
}

/// A per-operator scalar slider, bound to op.p1 (slot 1) or op.p2 (slot 2).
struct WarpParamSpec: Identifiable {
    /// 1 and 2 are the op's scalars; 3, 4 and 5 are the axis components, for a
    /// kind that needs another scalar and has no direction to aim. 6 is a
    /// third scalar for a kind that does aim.
    let slot: Int
    let label: String
    let icon: String
    let range: ClosedRange<Float>
    let defaultValue: Float
    var id: Int { slot }
    /// Degrees, edited on an angle ring ("Rotation (°)", "Phase (°)").
    var isAngle: Bool { label.contains("°") }
    var field: SpaceWarpField {
        switch slot {
        case 1: return .param1
        case 2: return .param2
        case 3: return .axisX
        case 4: return .axisY
        case 6: return .param3
        default: return .axisZ
        }
    }
}

/// Audio-facing presentation of one editable transform field. Instances are
/// generated by `SpaceWarpKind.musicFieldDescriptors` from `WarpDescriptor`, so
/// the Transformations editor and Music UI always expose the same parameters.
struct SpaceWarpMusicFieldDescriptor: Identifiable {
    let field: SpaceWarpField
    let label: String
    let icon: String
    let range: ClosedRange<Float>

    var id: String { field.rawValue }
}

/// A per-operator boolean OPTION (e.g. Box Fold "Hall of Mirrors"). Stored in the
/// op's `p2` slot as 0/1, so it only applies to transforms that don't use a slot-2
/// param. Flows live through the uniforms (no recompile) — the GPU warp fn branches.
struct WarpToggleSpec {
    let label: String
    let icon: String
}

/// Optional one-angle orientation control stored in the op's otherwise-unused
/// `axis.z` field. Coxeter uses it to rotate the complete mirror arrangement
/// around the vertical axis without changing the persisted or GPU struct layout.
struct WarpAngleSpec {
    let label: String
    let icon: String
    let range: ClosedRange<Float>
    let defaultValue: Float
}

/// Coarse family grouping for the add-menu, so related transforms cluster together
/// and the look-alikes are visibly distinguished (the radial trio Sphere Fold /
/// Sphere Inversion / Tube Fold sit side by side under one heading, etc.).
enum WarpFamily: String, CaseIterable {
    case mirror      = "Mirrors & Folds"
    case spaceCutting = "Space Cutting"
    case spherical   = "Spherical & Radial"
    case selfSimilar = "Self-Similar Repeats"
    case distortion  = "Bend & Wave"
    case rigid       = "Move & Turn"

    /// The raw value is the catalog key.
    var title: String { rawValue.localizedDisplay }
}

/// Everything about one transform kind — the single source of truth bridging the
/// CPU (UI, params, codegen) and the GPU (`gpuApplyFn` / `gpuDEScaleFn`).
struct WarpDescriptor {
    let kind: SpaceWarpKind
    let displayName: String
    let icon: String
    let family: WarpFamily       // add-menu grouping
    let tagline: String          // one-line plain-language "what it does" (shown on the card)
    let amountLabel: String      // verb for the master-amount slider
    let usesAxis: Bool           // whether the direction axis is meaningful
    let axisLabel: String        // noun for the 3 axis sliders ("Axis" / "Offset" / …)
    let defaultAxis: SIMD3<Float> // seed axis/normal for a fresh op of this kind
    let axisRange: ClosedRange<Float> // slider range of each axis component
    let defaultStrength: Float
    let strengthRange: ClosedRange<Float>
    let params: [WarpParamSpec]
    let toggle: WarpToggleSpec?  // optional boolean option (stored in op.p2)
    let sourceAngle: WarpAngleSpec? // optional vertical orientation (stored in op.axis.z)
    let gpuApplyFn: String       // Metal function name (must exist in Shaders.metal)
    let gpuDEScaleFn: String?    // Metal DE-divisor fn, or nil → contributes 1.0
    let blurb: String            // longer, contrastive description (shown under the hood)

    init(_ kind: SpaceWarpKind, _ displayName: String, icon: String, family: WarpFamily, tagline: String,
         amountLabel: String = "Amount",
         usesAxis: Bool = false, axisLabel: String = "Axis", defaultAxis: SIMD3<Float> = SIMD3<Float>(0, 1, 0),
         axisRange: ClosedRange<Float> = -1.0...1.0,
         defaultStrength: Float = 1.0, strengthRange: ClosedRange<Float> = 0.0...2.0,
         params: [WarpParamSpec] = [], toggle: WarpToggleSpec? = nil,
         sourceAngle: WarpAngleSpec? = nil,
         gpuApplyFn: String, gpuDEScaleFn: String? = nil, blurb: String) {
        self.kind = kind; self.displayName = displayName; self.icon = icon
        self.family = family; self.tagline = tagline
        self.amountLabel = amountLabel; self.usesAxis = usesAxis; self.axisLabel = axisLabel
        // A scalar kept in an axis component seeds that component.
        var seedAxis = defaultAxis
        for spec in params where (3...5).contains(spec.slot) { seedAxis[spec.slot - 3] = spec.defaultValue }
        self.defaultAxis = seedAxis
        self.axisRange = axisRange
        self.defaultStrength = defaultStrength
        self.strengthRange = kind.mixesByStrength ? 0...1 : strengthRange
        self.params = params; self.toggle = toggle; self.sourceAngle = sourceAngle
        self.gpuApplyFn = gpuApplyFn; self.gpuDEScaleFn = gpuDEScaleFn
        self.blurb = blurb
    }
}

enum WarpCatalog {
    /// The one place every transform is declared. Order = UI menu order.
    static let all: [WarpDescriptor] = [
        // ── Mirrors & Folds ─────────────────────────────────────────────────
        WarpDescriptor(.mirror, "Mirror Fold", icon: "square.on.square",
                       family: .mirror, tagline: "Fold every axis into one octant",
                       usesAxis: true, axisLabel: "Fold", defaultAxis: SIMD3<Float>(1, 1, 1),
                       axisRange: 0.0...1.0,
                       gpuApplyFn: "warpMirror",
                       blurb: "Folds each axis with abs() so the whole scene mirrors into one positive octant — the simplest reflection fold, applied on all three axes at once. Fold X / Y / Z set how far each axis folds; drag one to 0 to leave that axis unmirrored. Contrast: Plane Fold mirrors across ONE plane you aim; Kaleidoscope/Coxeter build repeating symmetry."),
        WarpDescriptor(.boxFold, "Box Fold", icon: "cube",
                       family: .mirror, tagline: "Fold back inside a box (Mandelbox)",
                       usesAxis: true, axisLabel: "Limit", defaultAxis: SIMD3<Float>(1, 1, 1),
                       axisRange: 0.1...2.0,
                       params: [WarpParamSpec(slot: 1, label: "Fold Limit", icon: "cube", range: 0.1...3.0, defaultValue: 1.0)],
                       toggle: WarpToggleSpec(label: "Hall of Mirrors", icon: "square.split.2x2"),
                       gpuApplyFn: "warpBoxFold",   // both modes isometric → no DE divisor
                       blurb: "The Mandelbox box fold: any coordinate past ±Fold-Limit is reflected back inside the box (once) — the classic Mandelbox building block. Limit X / Y / Z stretch the box along each axis as a multiple of Fold Limit. Turn on Hall of Mirrors to instead tile space into infinite IDENTICAL mirrored copies (the classic two-parallel-mirrors effect), each cell 2×Fold-Limit wide."),
        WarpDescriptor(.planeFold, "Plane Fold", icon: "triangle",
                       family: .mirror, tagline: "Reflect across a plane you aim",
                       amountLabel: "Fold",
                       usesAxis: true, defaultAxis: SIMD3<Float>(1, -1, 0),
                       defaultStrength: 1.0, strengthRange: 0.0...1.0,
                       params: [WarpParamSpec(slot: 1, label: "Distance", icon: "ruler", range: -2.0...2.0, defaultValue: 0.0)],
                       gpuApplyFn: "warpPlaneFold",   // conditional reflection (isometric) → no DE divisor
                       blurb: "Reflects space across ONE plane you aim with a normal vector (the Axis sliders) at the given Distance — Mandelbulber's kaleidoscopic-IFS fold (only points behind the plane are reflected). Stack several, each a mirror plane, to build Sierpinski / kaleidoscopic symmetry; add a Scale Repeat for self-similar depth. Contrast: Mirror Fold is fixed to the coordinate axes; this one points anywhere."),
        WarpDescriptor(.kaleidoscope, "Kaleidoscope", icon: "snowflake",
                       family: .mirror, tagline: "Fold the view into N wedges",
                       usesAxis: true,
                       params: [WarpParamSpec(slot: 1, label: "Segments", icon: "snowflake", range: 2.0...16.0, defaultValue: 6.0),
                                WarpParamSpec(slot: 2, label: "Rotation (°)", icon: "angle", range: -180...180, defaultValue: 0)],
                       gpuApplyFn: "warpKaleido",
                       blurb: "Folds the angle around an axis into N identical pie-slice wedges — classic flat kaleidoscope symmetry. The Axis sliders aim the kaleidoscope's spine (straight up by default, so the wedges lie in the XZ plane) and Rotation spins the wedges around it. Contrast: Coxeter is full 3-D polyhedral symmetry; this is 2-D rotational."),
        WarpDescriptor(.coxeter, "Coxeter", icon: "hexagon",
                       family: .spaceCutting, tagline: "{p,q} polyhedral mirror symmetry",
                       amountLabel: "Mirror",
                       defaultStrength: 1.0, strengthRange: 0.0...1.0,
                       params: [WarpParamSpec(slot: 1, label: "p", icon: "hexagon", range: 2.0...8.0, defaultValue: 5.0),
                                WarpParamSpec(slot: 2, label: "q", icon: "hexagon", range: 2.0...8.0, defaultValue: 3.0),
                                // axis.y: every saved Coxeter op already holds 1 there.
                                // Polyhedral groups are scale-free and ignore it.
                                WarpParamSpec(slot: 4, label: "Size", icon: "circle.dashed", range: 0.1...10.0, defaultValue: 1.0)],
                       sourceAngle: WarpAngleSpec(
                           label: "Source Angle", icon: "rotate.3d",
                           range: -Float.pi...Float.pi, defaultValue: 0
                       ),
                       gpuApplyFn: "warpCoxeter",
                       // Reflections are isometric; a hyperbolic group's sphere
                       // mirror inverts, which stretches distance.
                       gpuDEScaleFn: "warpCoxeterDEScale",
                       blurb: "Folds space into a {p,q} reflection group — full 3-D polyhedral mirror symmetry. {5,3}=icosahedral, {4,3}=octahedral, {3,3}=tetrahedral. 1/p+1/q=1/2 ({4,4}, {3,6}, {6,3}) tiles flat space in prisms; 1/p+1/q<1/2 (e.g. {7,3}, {5,4}) tiles the hyperbolic Poincaré ball inside the unit sphere, using a sphere-inversion mirror. For polyhedral {p,q}, Honeycomb r adds a fourth mirror and fills 3-D space with {p,q} cells: {4,3,4} is the flat cube honeycomb; {4,3,5}, {5,3,4}, {5,3,5} and {3,5,3} are hyperbolic honeycombs in the Poincaré ball. Size sets the flat tile or cell size, or the hyperbolic ball's radius. Source Angle rotates the complete mirror arrangement around the vertical axis, while Mirror blends between untouched and fully folded space. Contrast: Kaleidoscope is flat N-fold; this is the polyhedral generalization."),
        WarpDescriptor(.icosahedralCut, "Icosahedral Space Cut", icon: "hexagon.fill",
                       family: .spaceCutting, tagline: "Cut space into a fixed {5,3} chamber",
                       amountLabel: "Cut",
                       defaultStrength: 1.0, strengthRange: 0.0...1.0,
                       sourceAngle: WarpAngleSpec(
                           label: "Source Angle", icon: "rotate.3d",
                           range: -Float.pi...Float.pi, defaultValue: 0
                       ),
                       gpuApplyFn: "warpCoxeter",   // fixed {5,3}; shares the reflection kernel
                       blurb: "Three mirrors fold space into one chamber. The dodecahedron {5,3} and icosahedron {3,5} share these mirrors. Cut controls how far each point travels toward the chamber. Source Angle turns the mirrors around the vertical axis. Use Coxeter to edit the mirror angles."),
        WarpDescriptor(.mengerFold, "Menger Fold", icon: "square.grid.3x3",
                       family: .mirror, tagline: "Fold + sort into one octant (Menger)",
                       gpuApplyFn: "warpMengerFold",   // abs + permutation → isometric, no DE divisor
                       blurb: "Folds every axis into the positive octant (abs) then sorts the coordinates so the largest is on X — the octahedral prep the Menger sponge is built from. Alone it mirrors the scene into one wedge; stack a Scale + Offset Fold after it to grow true Menger / Sierpinski self-similarity. Contrast: Mirror Fold folds without sorting; this adds the 3-way symmetry the sponge needs."),
        WarpDescriptor(.offsetFold, "Offset Fold", icon: "square.on.square.dashed",
                       family: .mirror, tagline: "Mirror fold about an off-centre point",
                       usesAxis: true, axisLabel: "Offset", defaultAxis: SIMD3<Float>(0.5, 0.0, 0.0),
                       defaultStrength: 1.0, strengthRange: 0.0...1.0,
                       gpuApplyFn: "warpOffsetFold",   // fold + translate → isometric, no DE divisor
                       blurb: "p ↦ |p + Offset|: a mirror fold whose crease is shifted off the origin by the Offset vector, so the two sides fold ASYMMETRICALLY. This broken symmetry is what turns a plain octant fold into Mandelbox-like structure. Contrast: Mirror Fold creases exactly on the axes; this one you can slide."),
        WarpDescriptor(.mandelboxStep, "Mandelbox Step", icon: "cube.transparent",
                       family: .selfSimilar,
                       tagline: "One complete Mandelbox recurrence",
                       amountLabel: "Scale",
                       defaultStrength: -1.5, strengthRange: -3.0...3.0,
                       params: [WarpParamSpec(slot: 1, label: "Fold Limit", icon: "cube", range: 0.1...3.0, defaultValue: 1.0),
                                WarpParamSpec(slot: 2, label: "Min Radius", icon: "smallcircle.filled.circle", range: 0.05...1.0, defaultValue: 0.5),
                                WarpParamSpec(slot: 3, label: "Fixed Radius", icon: "circle.circle", range: 0.25...2.0, defaultValue: 1.0)],
                       gpuApplyFn: "warpMandelboxStep", gpuDEScaleFn: "warpMandelboxDEUpdate",
                       blurb: "Performs one full Mandelbox iteration: box fold, sphere fold, signed scale, then adds the ORIGINAL sample point p₀. Fixed Radius is the outer edge of the sphere fold (the classic set uses 1); Min Radius stays below it. Stack several identical steps over the Mandelbox Seed primitive to reveal the fractal one recurrence at a time. Unlike separately stacking Box Fold, Sphere Fold and Scale, this op retains p₀ and updates the derivative with the required +1 term."),
        WarpDescriptor(.mandelbulbStep, "Mandelbulb Step", icon: "circle.hexagongrid",
                       family: .selfSimilar,
                       tagline: "One complete Mandelbulb recurrence",
                       amountLabel: "Power",
                       usesAxis: true, axisLabel: "Julia C", defaultAxis: SIMD3<Float>(0.2, -0.15, 0.35),
                       axisRange: -2.0...2.0,
                       defaultStrength: 8, strengthRange: 2.0...16.0,
                       params: [WarpParamSpec(slot: 1, label: "Bailout", icon: "circle.dashed", range: 1.5...8.0, defaultValue: 4.0)],
                       toggle: WarpToggleSpec(label: "Julia", icon: "point.3.connected.trianglepath.dotted"),
                       gpuApplyFn: "warpMandelbulbStep", gpuDEScaleFn: "warpMandelbulbStep",
                       blurb: "Performs one Mandelbulb iteration: raise the point's radius to the Power, multiply both of its angles by the Power, then add the ORIGINAL sample point p₀. Put it in a group over the Bulb Seed primitive and repeat the group to reveal the bulb one pass at a time. A point that passes the Bailout radius stops moving, so extra passes cannot overflow. Julia adds the constant C instead of p₀. Other primitives work as the root too, with less exact distances near the poles."),
        // ── Spherical & Radial ──────────────────────────────────────────────
        WarpDescriptor(.sphereFold, "Sphere Fold", icon: "circle.circle",
                       family: .spherical, tagline: "Inflate the core outward (Mandelbox)",
                       params: [WarpParamSpec(slot: 1, label: "Min Radius", icon: "smallcircle.filled.circle", range: 0.05...2.0, defaultValue: 0.5),
                                WarpParamSpec(slot: 2, label: "Max Radius", icon: "circle.circle", range: 0.1...4.0, defaultValue: 1.0)],
                       gpuApplyFn: "warpSphereFold", gpuDEScaleFn: "warpSphereFoldDEScale",
                       blurb: "Pushes points NEAR the origin outward — inflating/thickening the core — while leaving the region past Max Radius untouched. The Mandelbox 'sphere fold'. Put a Move before it and the opposite Move after it to fold about a point off the origin. Contrast: Sphere Inversion SWAPS near↔far everywhere; Tube Fold does this only in the XZ plane."),
        WarpDescriptor(.inversion, "Sphere Inversion", icon: "globe",
                       family: .spherical, tagline: "Turn space inside-out (near ↔ far)",
                       usesAxis: true, axisLabel: "Centre", defaultAxis: SIMD3<Float>(0, 0, 0),
                       axisRange: -2.0...2.0,
                       params: [WarpParamSpec(slot: 1, label: "Radius", icon: "globe", range: 0.1...3.0, defaultValue: 1.0)],
                       gpuApplyFn: "warpInversion", gpuDEScaleFn: "warpInversionDEScale",
                       blurb: "A true conformal inversion through a sphere of the given Radius: points inside fly outward and points outside collapse inward — space turned inside-out. The Centre sliders move the sphere off the origin, which bends the result asymmetrically. Contrast: Sphere Fold only inflates the inside (the outside stays put); this one SWAPS near and far across the whole field."),
        WarpDescriptor(.rotate4D, "4D Rotate", icon: "move.3d",
                       family: .spherical, tagline: "Turn space inside out through a ring",
                       amountLabel: "Angle (°)", usesAxis: true,
                       defaultStrength: 60, strengthRange: -180...180,
                       params: [WarpParamSpec(slot: 1, label: "Radius", icon: "circle", range: 0.1...6.0, defaultValue: 1.5)],
                       gpuApplyFn: "warpRotate4D", gpuDEScaleFn: "warpRotate4D",
                       blurb: "Turns space through a fourth dimension. A ring of the given Radius around the axis stays still while everything else flows through it: in at one side, out at the other. A half turn swaps the inside with the outside, and a full turn returns to the start. Shapes keep their angles, so detail stays crisp. Contrast: Rotate turns everything rigidly; Sphere Inversion jumps straight to the inside-out view."),
        WarpDescriptor(.mobius, "Möbius", icon: "arrow.up.and.down.and.sparkles",
                       family: .spherical, tagline: "Slide space through a sphere, pole to pole",
                       amountLabel: "Shift", usesAxis: true,
                       defaultStrength: 0.5, strengthRange: -0.95...0.95,
                       params: [WarpParamSpec(slot: 1, label: "Radius", icon: "circle", range: 0.1...6.0, defaultValue: 1.5),
                                WarpParamSpec(slot: 2, label: "Twist (°)", icon: "arrow.triangle.2.circlepath", range: -180...180, defaultValue: 0)],
                       gpuApplyFn: "warpMobius", gpuDEScaleFn: "warpMobius",
                       blurb: "A true Möbius map: every sphere and plane stays a sphere or plane, and every angle is kept. The sphere of the given Radius maps onto itself. Shift slides everything along the axis, away from one pole and toward the other, so shapes near the first pole grow and shapes near the second shrink. Twist turns space around the same axis. Put Rotate, Scale and Move before and after it to reach any Möbius map."),
        WarpDescriptor(.circle, "Tube Fold", icon: "cylinder",
                       family: .spherical, tagline: "Sphere fold across an axis → tubes",
                       usesAxis: true,
                       params: [WarpParamSpec(slot: 1, label: "Inner Radius", icon: "smallcircle.filled.circle", range: 0.05...2.0, defaultValue: 0.5),
                                WarpParamSpec(slot: 2, label: "Outer Radius", icon: "circle.circle", range: 0.1...4.0, defaultValue: 1.0)],
                       gpuApplyFn: "warpCircle", gpuDEScaleFn: "warpCircleDEScale",
                       blurb: "Sphere Fold restricted to the plane across an axis — distance along the axis is left untouched — so it carves tube / cylinder structure instead of spherical blobs. The Axis sliders aim the tubes (vertical by default). Contrast: Sphere Fold is fully 3-D; this is its 2-D-in-the-plane sibling. (Formerly labelled 'Circle'.)"),
        WarpDescriptor(.shells, "Shells", icon: "circle.dotted",
                       family: .spherical, tagline: "Repeat in concentric shells",
                       params: [WarpParamSpec(slot: 1, label: "Spacing", icon: "circle.dotted", range: 0.1...4.0, defaultValue: 1.0),
                                WarpParamSpec(slot: 2, label: "Offset", icon: "arrow.up.left.and.arrow.down.right", range: 0.0...1.0, defaultValue: 0)],
                       gpuApplyFn: "warpShells", gpuDEScaleFn: "warpShellsDEScale",
                       blurb: "Folds the radius into evenly-spaced concentric shells, repeating the fractal outward like onion layers at a FIXED spacing. Offset slides every shell outward by that fraction of the spacing; a full turn of the slider lands back on the starting layout. Contrast: Scale Repeat spaces its copies so they GROW; these shells are equal thickness."),
        WarpDescriptor(.compressionShells, "Compression Shells", icon: "target",
                       family: .spherical, tagline: "Alternate positive and negative scale regions",
                       amountLabel: "Compression",
                       defaultStrength: 0.7, strengthRange: 0.0...1.5,
                       params: [
                           WarpParamSpec(slot: 1, label: "Outer Radius", icon: "circle", range: 0.1...4.0, defaultValue: 1.0),
                           WarpParamSpec(slot: 2, label: "Region Width", icon: "arrow.left.and.right", range: 0.02...0.12, defaultValue: 0.08),
                           WarpParamSpec(slot: 3, label: "Flat Core", icon: "circle.dashed", range: 0.05...0.95, defaultValue: 0.5),
                       ],
                       gpuApplyFn: "warpCompressionShells",
                       gpuDEScaleFn: "warpCompressionShellsDEScale",
                       blurb: "Places four flat-core radial regions at proportional radii: the outer size, two nested golden/Fibonacci scales (φ⁻¹ and φ⁻²), and 1−1/√2 ≈ 0.292893. Their signs alternate positive/negative, so one shell compresses while the next releases. Flat Core is the share of each region that moves as one piece; lower it for softer shoulders. Space between the regions is untouched; this is not a continuous ripple."),
        // ── Self-Similar Repeats ────────────────────────────────────────────
        WarpDescriptor(.juliaStep, "Julia Step", icon: "point.3.connected.trianglepath.dotted",
                       family: .selfSimilar, tagline: "Branch a shape by squaring its XY coordinates",
                       amountLabel: "Iterations", defaultStrength: 1, strengthRange: 0...16,   // warpJuliaStep clamps to the same limit
                       params: [WarpParamSpec(slot: 1, label: "Real", icon: "arrow.left.and.right", range: -2...2, defaultValue: -0.78),
                                WarpParamSpec(slot: 2, label: "Imaginary", icon: "arrow.up.and.down", range: -2...2, defaultValue: 0.156)],
                       gpuApplyFn: "warpJuliaStep", gpuDEScaleFn: "warpJuliaStepDEScale",
                       blurb: "Treat X and Y as one complex number. Each step squares it and adds the same offset. Try a sphere and raise Iterations to see the outline branch. To change the plane between steps, group a single iteration with Rotate and repeat the group."),
        WarpDescriptor(.scaleRepeat, "Scale Repeat", icon: "infinity",
                       family: .selfSimilar, tagline: "Nested copies, each one bigger by the Scale Factor",
                       params: [WarpParamSpec(slot: 1, label: "Scale Factor", icon: "infinity", range: 1.1...4.0, defaultValue: 2.0),
                                WarpParamSpec(slot: 2, label: "Zoom Phase", icon: "arrow.up.left.and.arrow.down.right", range: 0.0...1.0, defaultValue: 0),
                                WarpParamSpec(slot: 3, label: "Initial Radius", icon: "circle.dashed", range: 0.05...4.0, defaultValue: 1)],
                       gpuApplyFn: "warpScaleRepeat", gpuDEScaleFn: "warpScaleRepeatDEScale",
                       blurb: "Keeps only the part of the shape between the Initial Radius and Scale Factor times that radius, and repeats it in every ring inward and outward, each ring Scale Factor times bigger than the one inside it, like nested dolls. Anything outside that band never appears. If the copies look cut off, set Initial Radius to where the shape begins, then raise Scale Factor until the band reaches past its outer edge. Zoom Phase grows every copy until it takes the place of the next one, so sweeping it from 0 to 1 is an endless zoom that loops. Contrast: Shells repeat at an even spacing; here each ring is bigger than the last."),
        WarpDescriptor(.spiralRepeat, "Spiral Repeat", icon: "arrow.triangle.2.circlepath",
                       family: .selfSimilar, tagline: "Turn each nested copy as its size changes",
                       amountLabel: "Turn per Copy", usesAxis: true, defaultAxis: SIMD3<Float>(0, 0, 1),
                       defaultStrength: 25, strengthRange: -180...180,
                       params: [WarpParamSpec(slot: 1, label: "Scale Factor", icon: "infinity", range: 1.1...4, defaultValue: 1.6),
                                WarpParamSpec(slot: 2, label: "Zoom Phase", icon: "arrow.up.left.and.arrow.down.right", range: 0...1, defaultValue: 0),
                                WarpParamSpec(slot: 6, label: "Initial Radius", icon: "circle.dashed", range: 0.1...2, defaultValue: 1)],
                       gpuApplyFn: "warpSpiralRepeat", gpuDEScaleFn: "warpSpiralRepeatDEScale",
                       blurb: "Each concentric band samples the same shape at a new scale and angle. Set the turn to zero for ordinary Scale Repeat. Try a box, then turn successive copies to make the corners trace a spiral. Zoom Phase travels through one complete cycle. If the copies look cut off, set Initial Radius to where the shape begins."),
        WarpDescriptor(.helicalRepeat, "Helical Repeat", icon: "stairs",
                       family: .selfSimilar, tagline: "Stack copies up a spiral staircase",
                       amountLabel: "Turn per Layer", defaultStrength: 60, strengthRange: -180...180,
                       params: [WarpParamSpec(slot: 1, label: "Rise", icon: "arrow.up.and.down", range: 0.05...6, defaultValue: 1.2),
                                WarpParamSpec(slot: 2, label: "Orbit Radius", icon: "circle.dashed", range: 0...4, defaultValue: 1)],
                       gpuApplyFn: "warpHelicalRepeat",
                       blurb: "Each layer places the shape one rise higher and turns it around Y. A 60° turn makes six layers per revolution. Orbit Radius moves the copies away from the axis. Increase Rise if the layer boundaries cut through the shape."),
        WarpDescriptor(.ringWrap, "Ring Wrap", icon: "circle.dotted.and.circle",
                       family: .selfSimilar, tagline: "Bend a row of copies into a ring",
                       amountLabel: "Ring Radius", usesAxis: true,
                       defaultStrength: 2.5, strengthRange: 0.2...6,
                       params: [WarpParamSpec(slot: 1, label: "Copies", icon: "circle.hexagonpath", range: 1...24, defaultValue: 6)],
                       gpuApplyFn: "warpRingWrap", gpuDEScaleFn: "warpRingWrapDEScale",
                       blurb: "Places copies of the shape around a ring and curves each one to follow it. The shape's Z direction runs along the ring. If neighbours cut into each other, raise Ring Radius or lower Copies. With one copy, a long shape bends all the way round. Contrast: Kaleidoscope mirrors wedges without bending them; Helical Repeat climbs as it turns."),
        WarpDescriptor(.tiling, "Tiling", icon: "grid",
                       family: .selfSimilar, tagline: "Repeat space into an infinite lattice",
                       usesAxis: true, axisLabel: "Cell", defaultAxis: SIMD3<Float>(1, 1, 1),
                       axisRange: 0.0...2.0,
                       params: [WarpParamSpec(slot: 1, label: "Cell Size", icon: "grid", range: 0.2...6.0, defaultValue: 2.0)],
                       toggle: WarpToggleSpec(label: "Mirror Cells", icon: "square.split.2x2"),
                       gpuApplyFn: "warpTiling",   // per-cell translation → isometric, no DE divisor
                       blurb: "Wraps space into an infinite grid of identical cells of the given Cell Size, tiling the whole fractal in every direction like a crystal lattice. Cell X / Y / Z stretch the cell along each axis as a multiple of Cell Size; drag one to 0 to stop repeating along that axis (a single row, or a floor). Mirror Cells flips every other cell so neighbours meet without a seam. Contrast: Shells/Scale Repeat tile RADIALLY (outward rings); this tiles the CARTESIAN grid."),
        WarpDescriptor(.scale, "Scale", icon: "arrow.up.left.and.arrow.down.right.circle",
                       family: .selfSimilar, tagline: "Uniform zoom — the IFS fold→scale step",
                       amountLabel: "Scale", defaultStrength: 2.0, strengthRange: -3.0...3.0,
                       gpuApplyFn: "warpScale", gpuDEScaleFn: "warpScaleDEScale",
                       blurb: "A plain uniform scale of the domain (the master slider IS the factor). On its own it just zooms; its real job is BETWEEN folds — a fold then a Scale then another fold is the Iterated-Function-System step that grows Sierpinski / Menger structure. Stack fold→Scale→fold→Scale for a few levels of true self-similarity. Contrast: Scale Repeat bakes infinite growing copies in one op; this is the single, composable scale you place by hand."),
        // ── Bend & Wave (non-fold distortions) ──────────────────────────────
        WarpDescriptor(.vortex, "Vortex", icon: "hurricane",
                       family: .distortion, tagline: "Swirl the centre and keep the outside still",
                       amountLabel: "Centre Turn", usesAxis: true, defaultAxis: SIMD3<Float>(0, 0, 1),
                       defaultStrength: 210, strengthRange: -360...360,
                       params: [WarpParamSpec(slot: 1, label: "Radius", icon: "circle", range: 0.05...6, defaultValue: 1.8)],
                       gpuApplyFn: "warpVortex", gpuDEScaleFn: "warpVortexDEScale",
                       blurb: "The turn is strongest near the origin and fades smoothly to zero at the radius. Choose the axis to aim the swirl. Put Move before Vortex and its opposite after it to shift the centre."),
        WarpDescriptor(.pinchBulge, "Pinch & Bulge", icon: "arrow.up.left.and.down.right.and.arrow.up.right.and.down.left",
                       family: .distortion, tagline: "Narrow or inflate a region around a point",
                       amountLabel: "Pinch / Bulge", usesAxis: true, axisLabel: "Centre",
                       defaultAxis: .zero, axisRange: -3...3, defaultStrength: 0.8, strengthRange: -0.9...0.9,
                       params: [WarpParamSpec(slot: 1, label: "Radius", icon: "circle", range: 0.05...6, defaultValue: 2)],
                       gpuApplyFn: "warpPinchBulge", gpuDEScaleFn: "warpPinchBulgeDEScale",
                       blurb: "Drag left of zero to pinch the shape or right to make it bulge. A bulge pulls the grid of sample points inward, making the rendered shape expand. The centre and everything outside the radius stay fixed."),
        WarpDescriptor(.twist, "Twist", icon: "tornado",
                       family: .distortion, tagline: "Screw space around an axis",
                       amountLabel: "Twist", usesAxis: true, defaultStrength: 0.6,
                       toggle: WarpToggleSpec(label: "Reverse Twist", icon: "arrow.uturn.backward"),
                       gpuApplyFn: "warpTwist", gpuDEScaleFn: "warpTwistDEScale",
                       blurb: "Rotates space progressively along an axis. Reverse Twist changes the handedness of the spiral."),
        WarpDescriptor(.bend, "Bend", icon: "wind",
                       family: .distortion, tagline: "Bow space around an axis",
                       amountLabel: "Bend", usesAxis: true, defaultStrength: 0.6,
                       gpuApplyFn: "warpBend", gpuDEScaleFn: "warpBendDEScale",
                       blurb: "Bows space around an axis, curving straight structure into arcs. Contrast: Twist rotates about the axis; Bend curves toward it."),
        WarpDescriptor(.ripple, "Ripple", icon: "waveform.path",
                       family: .distortion, tagline: "Wavy displacement along an axis",
                       amountLabel: "Ripple", usesAxis: true, defaultStrength: 0.6,
                       params: [WarpParamSpec(slot: 1, label: "Frequency", icon: "waveform.path", range: 0.1...8.0, defaultValue: 2.0),
                                WarpParamSpec(slot: 2, label: "Phase (°)", icon: "angle", range: -180...180, defaultValue: 0)],
                       gpuApplyFn: "warpRipple", gpuDEScaleFn: "warpRippleDEScale",
                       blurb: "Displaces space along an axis in a sine wave. Phase slides the crests along the axis while keeping their spacing and height."),
        // ── Move & Turn (rigid motions between the other steps) ─────────────
        WarpDescriptor(.rotate, "Rotate", icon: "rotate.3d",
                       family: .rigid, tagline: "Turn space about an axis",
                       amountLabel: "Angle (°)", usesAxis: true,
                       defaultStrength: 45, strengthRange: -180...180,
                       gpuApplyFn: "warpRotate",   // rigid → no DE divisor
                       blurb: "Turns all of space by the Angle about the axis you aim. Alone it only re-orients the scene; placed BETWEEN folds and a Scale it is the rotation step of a kaleidoscopic IFS, where a few degrees reshape the whole fractal. Contrast: Twist turns by an amount that grows along the axis; this turns everything equally."),
        WarpDescriptor(.translate, "Move", icon: "arrow.up.and.down.and.arrow.left.and.right",
                       family: .rigid, tagline: "Shift space by an offset",
                       usesAxis: true, axisLabel: "Offset", defaultAxis: SIMD3<Float>(0.5, 0, 0),
                       axisRange: -2.0...2.0,
                       defaultStrength: 1.0, strengthRange: 0.0...1.0,
                       gpuApplyFn: "warpTranslate",   // rigid → no DE divisor
                       blurb: "Slides all of space by the Offset vector, scaled by Amount. Use it to move the centre of whatever comes next: a Move before a Twist, Bend or fold and the opposite Move after it pivots that step about a point off the origin. Contrast: Offset Fold also shifts but then mirrors; this only shifts."),
    ]

    private static let byKind: [SpaceWarpKind: WarpDescriptor] =
        Dictionary(uniqueKeysWithValues: all.map { ($0.kind, $0) })

    static func descriptor(for kind: SpaceWarpKind) -> WarpDescriptor {
        byKind[kind] ?? all[0]
    }

    /// A random "Surprise Me" stack (2–4 ops) drawn from a palette weighted toward the
    /// structure-forming folds/repeats so the result reliably looks like *something*.
    /// Params and axes are randomized within each op's valid ranges.
    static let randomPalette: [SpaceWarpKind] = [
            .mirror, .boxFold, .sphereFold, .inversion, .kaleidoscope, .mengerFold,
            .tiling, .scaleRepeat, .shells, .compressionShells, .coxeter, .twist,
            .offsetFold, .circle, .vortex, .spiralRepeat, .pinchBulge, .helicalRepeat,
            .ringWrap, .rotate4D, .mobius,
        ]

    /// Eligibility is mandatory so a future pack UI cannot accidentally construct
    /// locked Education operators. Just Use can pass the complete palette.
    static func randomStack(
        from eligibleKinds: Set<SpaceWarpKind>
    ) -> [SpaceWarpOpValue]? {
        let palette = randomPalette.filter(eligibleKinds.contains)
        guard !palette.isEmpty else { return nil }
        let n = Int.random(in: 2...4)
        return (0..<n).map { _ in
            let kind = palette.randomElement()!
            var op = SpaceWarpOpValue(kind: kind)
            let sr = kind.strengthRange
            op.strength = Float.random(in: Swift.max(sr.lowerBound, 0.4)...sr.upperBound)
            for spec in kind.params {
                // A band far from the shape would leave the scene empty.
                if spec.label == "Initial Radius" { continue }
                op[spec.field] = Float.random(in: spec.range)
            }
            if kind.usesAxis {
                let range = kind.axisRange
                op.axis = SIMD3<Float>(.random(in: range), .random(in: range), .random(in: range))
            }
            return op
        }
    }
}

/// How a repeat group feeds one pass into the next. Ordinary groups simply repeat
/// their child pipeline. A Mandelbox recurrence additionally adds the point that
/// entered the group after each pass (the visible group-level `+ p₀` feedback).
enum SpaceWarpGroupMode: String, Codable, Hashable, Sendable {
    case repeatOutput
    case mandelboxRecurrence
}

/// Mark a contiguous series as one repeat group. The flat editable array remains
/// backward-compatible; shared metadata tells the packer/GPU to feed each pass's
/// output into the next without duplicating the operators.
func warpGroup(_ ops: [SpaceWarpOpValue], iterations: Int,
               mode: SpaceWarpGroupMode = .repeatOutput) -> [SpaceWarpOpValue] {
    guard !ops.isEmpty else { return [] }
    let groupID = UUID()
    let clamped = min(max(iterations, 1), Int(kMaxSpaceWarpGroupIterations))
    return ops.map { value in
        var op = value
        op.groupID = groupID
        op.groupIterations = clamped
        op.groupMode = mode
        return op
    }
}

/// Build one op from its kind defaults, overriding only the given fields.
/// Each call mints a fresh UUID.
func warpOp(_ kind: SpaceWarpKind, strength: Float? = nil,
            p1: Float? = nil, p2: Float? = nil, axis: SIMD3<Float>? = nil) -> SpaceWarpOpValue {
    var op = SpaceWarpOpValue(kind: kind)
    if let strength { op.strength = strength }
    if let p1 { op.p1 = p1 }
    if let p2 { op.p2 = p2 }
    if let axis { op.axis = axis }
    return op
}

/// The general Möbius map p ↦ move + scale · Rot · J(p − centre), where J is the
/// inversion x ↦ radius² · x/|x|² when `inverts` is on and the identity when off.
/// Every Möbius map of space has this form, which is what lets a run of Rotate,
/// Scale, Move and Sphere Inversion become one step. `limitsStretch` keeps
/// Sphere Inversion's clamp on the inversion factor (0.05…20).
/// A Möbius map described by what it does: space flows away from `source` and
/// toward `sink`, by a factor of `flow` at those points, turning by `twist`
/// around the line that joins them. (The classical normal form of a
/// loxodromic map.)
struct SpaceWarpMobiusFixedPoints: Codable, Hashable, Sendable {
    var source = SIMD3<Float>(0, -1, 0)
    var sink = SIMD3<Float>(0, 1, 0)
    var flow: Float = 2
    var twistDegrees: Float = 0

    static let flowRange: ClosedRange<Float> = 0.05...20
}

struct SpaceWarpMobiusValue: Codable, Hashable, Sendable {
    /// Set while the step is edited by its source and sink. The fields below
    /// are then derived from it, and remain what the renderer packs.
    var fixedPoints: SpaceWarpMobiusFixedPoints?
    var centre: SIMD3<Float> = .zero
    var inverts = false
    var radius: Float = 1
    var limitsStretch = true
    var scale: Float = 1
    var rotationAxis: SIMD3<Float> = SIMD3(0, 1, 0)
    var rotationDegrees: Float = 0
    var move: SIMD3<Float> = .zero

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fixedPoints = try c.decodeIfPresent(SpaceWarpMobiusFixedPoints.self, forKey: .fixedPoints)
        centre = try c.decodeIfPresent(SIMD3<Float>.self, forKey: .centre) ?? .zero
        inverts = try c.decodeIfPresent(Bool.self, forKey: .inverts) ?? false
        radius = try c.decodeIfPresent(Float.self, forKey: .radius) ?? 1
        limitsStretch = try c.decodeIfPresent(Bool.self, forKey: .limitsStretch) ?? true
        scale = try c.decodeIfPresent(Float.self, forKey: .scale) ?? 1
        rotationAxis = try c.decodeIfPresent(SIMD3<Float>.self, forKey: .rotationAxis) ?? SIMD3(0, 1, 0)
        rotationDegrees = try c.decodeIfPresent(Float.self, forKey: .rotationDegrees) ?? 0
        move = try c.decodeIfPresent(SIMD3<Float>.self, forKey: .move) ?? .zero
    }

    static let radiusBounds: ClosedRange<Float> = 1e-4...1e3
    static let scaleBounds: ClosedRange<Float> = 1e-3...1e3

    /// The values the packer uses: finite, radius and scale inside their bounds
    /// (so radius² and |scale|·radius² stay finite in Float).
    var packedRadius: Float {
        radius.isFinite ? min(max(radius, Self.radiusBounds.lowerBound), Self.radiusBounds.upperBound) : 1
    }
    /// The centre belongs to the inversion. With Inversion off it has no
    /// control on screen and no effect: the step is move + scale · Rot · p.
    var packedCentre: SIMD3<Float> {
        inverts && centre.x.isFinite && centre.y.isFinite && centre.z.isFinite ? centre : .zero
    }
    var packedScale: Float {
        guard scale.isFinite, scale != 0 else { return 1 }
        let size = min(max(abs(scale), Self.scaleBounds.lowerBound), Self.scaleBounds.upperBound)
        return scale < 0 ? -size : size
    }
    /// Unit rotation with a real part ≥ 0.
    var packedRotation: simd_quatd {
        let axis = simd_normalize(SIMD3<Double>(spaceWarpUnitAxis(rotationAxis, for: .rotate)))
        let degrees = rotationDegrees.isFinite ? Double(rotationDegrees) : 0
        let turn = simd_quatd(angle: degrees * .pi / 180, axis: axis)
        return turn.real < 0 ? simd_quatd(vector: -turn.vector) : turn
    }

    /// CPU twin of `warpMobiusGeneral`.
    func apply(_ p: SIMD3<Double>) -> SIMD3<Double> {
        let x = p - SIMD3<Double>(packedCentre)
        var factor = Double(packedScale)
        if inverts {
            let radius2 = Double(packedRadius) * Double(packedRadius)
            let r2 = simd_length_squared(x)
            factor *= limitsStretch ? min(max(radius2 / max(r2, 1e-6), 0.05), 20) : radius2 / max(r2, 1e-300)
        }
        return SIMD3<Double>(move) + packedRotation.act(x) * factor
    }
}

/// One operator instance in the stack (Swift-side editable model). Mirrors the
/// packed C `SpaceWarpOp`.
struct SpaceWarpOpValue: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var type: Int32
    var strength: Float
    var p1: Float
    private var scalar2: Float = 0
    private var reverseTwist: Bool?
    private var ripplePhaseDegrees: Float?
    private var kaleidoscopeRotationDegrees: Float?
    private var shellOffset: Float?
    private var control2: Float?
    private var storedAxis: SIMD3<Float>
    private var controlAxis: SIMD3<Float>?
    /// Spiral Repeat only: where the kept band begins. Omitted means 1.
    private var initialRadius: Float?
    var isEnabled: Bool
    /// Contiguous ops sharing an id execute as one repeat group. Optional fields
    /// make pre-group scene files decode as the original flat, one-pass stack.
    var groupID: UUID?
    /// Omitted means on. Bypassing a group preserves each child's own switch.
    var groupEnabled: Bool?
    var groupIterations: Int?
    var groupMode: SpaceWarpGroupMode?
    /// Display name of a saved group instance. Never packed into Metal.
    var groupName: String?
    /// Möbius only: how much of the exact step-safety term the march applies.
    /// Omitted means 1, the exact bound. See `warpMobius`.
    var stepSafety: Float?

    /// Set when the user unticks this step on the Transforms page: Combine
    /// leaves it as it is, so the steps on each side combine separately.
    var keepsSeparate: Bool?

    /// Möbius only: present for the general form, which packs into two slots.
    /// Absent for the Shift / Twist form made by the add menu.
    var general: SpaceWarpMobiusValue?

    var isGeneralMobius: Bool { type == SpaceWarpKind.mobius.rawValue && general != nil }
    /// GPU slots this step occupies. The stack's limit of 8 counts slots.
    var packedSlotCount: Int { isGeneralMobius ? 2 : 1 }

    static func generalMobius(_ value: SpaceWarpMobiusValue) -> SpaceWarpOpValue {
        var op = SpaceWarpOpValue(kind: .mobius)
        op.strength = 0
        op.p2 = 0
        op.general = value
        return op
    }

    /// A general step takes no music mapping: its packed numbers are derived
    /// from several controls at once.
    var musicFieldDescriptors: [SpaceWarpMusicFieldDescriptor] {
        general != nil ? [] : kind.musicFieldDescriptors
    }
    func musicFieldDescriptor(_ field: SpaceWarpField) -> SpaceWarpMusicFieldDescriptor? {
        musicFieldDescriptors.first(where: { $0.field == field })
    }
    var displayTagline: String {
        isGeneralMobius ? String(localized: "Several steps combined into one Möbius map") : kind.tagline
    }

    static let stepSafetyRange: ClosedRange<Float> = 0...2
    var effectiveStepSafety: Float {
        min(max(stepSafety ?? 1, Self.stepSafetyRange.lowerBound), Self.stepSafetyRange.upperBound)
    }

    var kind: SpaceWarpKind { SpaceWarpKind(rawValue: type) ?? .twist }

    // These controls occupy a formerly unused GPU slot. Their named scene
    // keys distinguish an authored value from arbitrary p2 data in older files.
    private enum CodingKeys: String, CodingKey {
        case id, type, strength, p1, isEnabled, groupID, groupEnabled, groupIterations, groupMode, groupName
        case stepSafety
        case general = "mobius"
        case keepsSeparate
        case scalar2 = "p2"
        case storedAxis = "axis"
        case reverseTwist, ripplePhaseDegrees, kaleidoscopeRotationDegrees, shellOffset
        case control2
        case controlAxis
        case initialRadius
    }

    /// Kinds whose axis sliders (or Source Angle, in `axis.z`) were added after
    /// scenes of that kind already existed. Those scenes carry an `axis` the
    /// transform never read, so the authored value lives under `controlAxis`
    /// and a scene without it gets the kind's default, rendering as it always
    /// did. `axis` in the file is left as it was for older builds to read.
    private static func axisIsLateControl(_ type: Int32) -> Bool {
        switch SpaceWarpKind(rawValue: type) {
        case .kaleidoscope, .circle, .inversion, .tiling, .icosahedralCut,
             .mirror, .boxFold, .mandelboxStep, .compressionShells, .scaleRepeat: return true
        default: return false
        }
    }

    var axis: SIMD3<Float> {
        get {
            guard Self.axisIsLateControl(type) else { return storedAxis }
            return controlAxis ?? kind.descriptor.defaultAxis
        }
        set {
            guard Self.axisIsLateControl(type) else { storedAxis = newValue; return }
            controlAxis = newValue == kind.descriptor.defaultAxis ? nil : newValue
        }
    }

    var p3: Float {
        get { initialRadius ?? 1 }
        set { initialRadius = newValue == 1 ? nil : newValue }
    }

    var p2: Float {
        get {
            switch SpaceWarpKind(rawValue: type) {
            case .twist: return reverseTwist == true ? 1 : 0
            case .ripple: return ripplePhaseDegrees ?? 0
            case .kaleidoscope: return kaleidoscopeRotationDegrees ?? 0
            case .shells: return shellOffset ?? 0
            case .scaleRepeat, .tiling: return control2 ?? 0
            default: return scalar2
            }
        }
        set {
            switch SpaceWarpKind(rawValue: type) {
            case .twist: reverseTwist = newValue > 0.5 ? true : nil
            case .ripple: ripplePhaseDegrees = newValue == 0 ? nil : newValue
            case .kaleidoscope: kaleidoscopeRotationDegrees = newValue == 0 ? nil : newValue
            case .shells: shellOffset = newValue == 0 ? nil : newValue
            case .scaleRepeat, .tiling: control2 = newValue == 0 ? nil : newValue
            default: scalar2 = newValue
            }
        }
    }

    /// A fresh op seeded with sensible defaults for `kind` (from its descriptor).
    /// Match precomputedGPUOp, including radii that depend on a sibling field.
    /// A lower bound alone still leaves room to zoom out above the design range.
    func parameterMinimum(_ slot: Int) -> Float? {
        switch (kind, slot) {
        case (.vortex, 1), (.pinchBulge, 1), (.helicalRepeat, 1), (.tiling, 1), (.rotate4D, 1), (.mobius, 1),
             (.mandelboxStep, 3), (.circle, 1), (.inversion, 1),
             (.scaleRepeat, 3), (.spiralRepeat, 6): return 0.05
        case (.helicalRepeat, 2): return 0
        case (.mandelbulbStep, 1): return 1.5
        case (.mandelboxStep, 1), (.mandelboxStep, 2), (.ripple, 1),
             (.boxFold, 1), (.sphereFold, 1): return 0.01
        case (.sphereFold, 2): return max(p1, 0.01) + 0.01
        case (.circle, 2): return max(p1, 0.05) + 0.05
        case (.shells, 1), (.compressionShells, 1): return 0.1
        case (.scaleRepeat, 1), (.spiralRepeat, 1): return 1.1
        default: return nil
        }
    }

    func parameterIsFixed(_ slot: Int) -> Bool {
        kind.isDiscreteParameter(slot) || (kind == .compressionShells && (slot == 2 || slot == 3))
            || (kind == .mandelboxStep && slot == 2)
    }

    func parameterSliderRange(_ spec: WarpParamSpec) -> ClosedRange<Float> {
        if kind == .mandelboxStep && spec.slot == 2 {
            return 0.01...(0.99 * max(axis.x, 0.05))
        }
        guard let floor = parameterMinimum(spec.slot), floor > spec.range.lowerBound else { return spec.range }
        return floor...max(spec.range.upperBound, floor + 1)
    }

    func sliderParameter(_ value: Float, spec: WarpParamSpec) -> Float {
        if parameterIsFixed(spec.slot) {
            let range = parameterSliderRange(spec)
            let v = kind.isDiscreteParameter(spec.slot) ? value.rounded() : value
            return min(range.upperBound, max(range.lowerBound, v))
        }
        return max(parameterMinimum(spec.slot) ?? -Float.greatestFiniteMagnitude, value)
    }

    init(kind: SpaceWarpKind) {
        let d = kind.descriptor
        self.id = UUID()
        self.type = kind.rawValue
        self.strength = d.defaultStrength
        self.p1 = d.params.first(where: { $0.slot == 1 })?.defaultValue ?? 0
        self.storedAxis = d.defaultAxis
        self.isEnabled = true
        self.groupID = nil
        self.groupIterations = nil
        self.groupMode = nil
        if let sourceAngle = d.sourceAngle {
            self.axis.z = sourceAngle.defaultValue
        }
        self.p2 = d.params.first(where: { $0.slot == 2 })?.defaultValue ?? 0
    }

    /// One editable scalar, addressed the way the editors, recipes and music
    /// mappings name it.
    subscript(field: SpaceWarpField) -> Float {
        get {
            switch field {
            case .strength: return strength
            case .param1: return p1
            case .param2: return p2
            case .param3: return p3
            case .axisX: return axis.x
            case .axisY: return axis.y
            case .axisZ: return axis.z
            }
        }
        set {
            switch field {
            case .strength: strength = newValue
            case .param1: p1 = newValue
            case .param2: p2 = newValue
            case .param3: p3 = newValue
            case .axisX: axis.x = newValue
            case .axisY: axis.y = newValue
            case .axisZ: axis.z = newValue
            }
        }
    }

    init(id: UUID = UUID(), type: Int32, strength: Float, p1: Float, p2: Float,
         axis: SIMD3<Float>, isEnabled: Bool, groupID: UUID? = nil,
         groupEnabled: Bool? = nil, groupIterations: Int? = nil, groupMode: SpaceWarpGroupMode? = nil) {
        self.id = id; self.type = type; self.strength = strength
        self.p1 = p1; self.storedAxis = axis; self.isEnabled = isEnabled
        self.groupID = groupID; self.groupEnabled = groupEnabled
        self.groupIterations = groupIterations
        self.groupMode = groupMode
        self.p2 = p2
    }

    var effectiveGroupEnabled: Bool { groupID == nil || groupEnabled != false }

    var isEffectivelyEnabled: Bool { isEnabled && effectiveGroupEnabled }

    var effectiveGroupIterations: Int {
        min(max(groupIterations ?? 1, 1), Int(kMaxSpaceWarpGroupIterations))
    }

    var effectiveGroupMode: SpaceWarpGroupMode {
        groupMode ?? .repeatOutput
    }

    /// Add a music offset to one field, clamped to that field's range for this kind.
    /// Used by the snapshot fold so audio modulation stays inside valid bounds.
    /// The range is widened to include the authored value, so a value the user
    /// set past the catalog range (slider range override) is not snapped back on
    /// the first audio frame — the same rule `ParameterRangeOverrides` gives the
    /// routed controls. GPU-safety floors are still applied by the packer.
    mutating func applyAudioDelta(_ delta: Float, field: SpaceWarpField) {
        let base = self[field]
        let r = kind.range(for: field)
        let lower = min(r.lowerBound, base)
        let upper = max(r.upperBound, base)
        self[field] = min(upper, max(lower, base + delta))
    }
}

extension Array where Element == SpaceWarpOpValue {
    /// Re-establish the "one groupID names ONE contiguous run" invariant on a stack
    /// decoded from a file. Every in-app edit preserves contiguity (grouping requires
    /// adjacency, moves carry whole units, `warpGroup` mints a fresh id per slice),
    /// but scene/preset JSON is external input: a hand-edited, merged, or foreign
    /// file can repeat a groupID after an interloper op. The Transformations editor
    /// (StackUnit ForEach identity, group cards, groupID-scoped mutations) all assume
    /// the invariant, so heal at decode instead of trusting it: each later fragment
    /// keeps its ops and repeat metadata but becomes its OWN group with a fresh id
    /// ([G, x, G] → [G, x, G′]). The GPU packer already encodes non-adjacent runs as
    /// independent groups, so this changes nothing about how the stack renders.
    func normalizingGroupContiguity() -> [SpaceWarpOpValue] {
        var healed: [SpaceWarpOpValue] = []
        healed.reserveCapacity(count)
        var closedGroups: Set<UUID> = []  // ids whose contiguous run has already ended
        var currentRun: UUID?             // groupID of the run being walked (nil = ungrouped)
        var replacementID: UUID?          // fresh id while the current run re-uses a closed id
        var groupEnabled: Bool?
        for var op in self {
            if op.groupID != currentRun {
                // Run boundary: the group that just ended can never legally continue.
                if let finished = currentRun { closedGroups.insert(finished) }
                currentRun = op.groupID
                // The first step owns the switch even if that step is disabled.
                groupEnabled = currentRun == nil ? nil : op.groupEnabled
                // Per-FRAGMENT replacement (not a per-groupID map): [G, x, G, y, G]
                // must yield THREE distinct groups, or the heal re-splits itself.
                replacementID = nil
                if let groupID = op.groupID, closedGroups.contains(groupID) {
                    replacementID = UUID()
                }
            }
            if let replacementID { op.groupID = replacementID }
            op.groupEnabled = groupEnabled
            healed.append(op)
        }
        return healed
    }
}

// The warp stack renders via the bundled, count-driven runtime loop
// (`spaceWarpStackTransform` in Shaders.metal), driven entirely by the per-frame
// `cSpaceWarpStack` pack below — so EVERY edit (structural or slider) is a live
// uniform write and nothing recompiles a shader.
//
// A former `SpaceWarpStackCodegen` emitted an UNROLLED, type-specialized variant
// compiled into a swapped-in library on each structural edit. It was removed: that
// unroll FROZE the op count at edit time, while the live per-frame pack's count
// depends on slider values (the simplifier drops strength≤0 ops and coalesces
// full-strength folds). The two desynced, so slider drags fed array slots the
// frozen shader never read — the sliders went dead. Uniform-driven removes the
// freeze (and the per-edit recompile hitch). If a specialized variant is ever
// reintroduced for speed, its op count must NOT depend on live-edited values.

/// Inputs to the per-operator GPU math. Strength, group markers and Coxeter's
/// source angle are copied independently of the operands they leave unchanged.
private struct WarpBakeInputs: Equatable {
    let type: Int32
    let p1: Float
    let p2: Float
    let axis: SIMD3<Float>
    let p3: Float

    init(_ op: SpaceWarpOpValue) {
        type = op.type
        p3 = op.p3
        switch op.type {
        case SpaceWarpKind.coxeter.rawValue:
            // Mirror data depends on the integer symmetry orders, the honeycomb
            // order r (axis.x, 0 = none) and, for Euclidean / hyperbolic groups,
            // the Size (axis.y).
            p1 = max(op.p1.rounded(), 2)
            p2 = max(op.p2.rounded(), 2)
            axis = SIMD3<Float>(max(op.axis.x.rounded(), 0), op.axis.y, 0)
        case SpaceWarpKind.icosahedralCut.rawValue:
            p1 = 5
            p2 = 3
            axis = .zero
        default:
            p1 = op.p1
            p2 = op.p2
            axis = op.axis
        }
    }

    var kind: SpaceWarpKind { SpaceWarpKind(rawValue: type) ?? .twist }

    var ripplePhaseRadians: Float { p2 * (.pi / 180) }

    func matchesExceptP2(_ other: Self) -> Bool {
        type == other.type && p1.bitPattern == other.p1.bitPattern
            && p3.bitPattern == other.p3.bitPattern
            && axis.x.bitPattern == other.axis.x.bitPattern
            && axis.y.bitPattern == other.axis.y.bitPattern
            && axis.z.bitPattern == other.axis.z.bitPattern
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.p2.bitPattern == rhs.p2.bitPattern && lhs.matchesExceptP2(rhs)
    }
}

/// The guide and the GPU must use the same pole for the wedge seam.
func spaceWarpUnitAxis(_ axis: SIMD3<Float>, for kind: SpaceWarpKind) -> SIMD3<Float> {
    let length = simd_length(axis)
    let n = length > 1e-6 ? axis / length : SIMD3<Float>(0, 1, 0)
    if (kind == .kaleidoscope || kind == .ringWrap) && n.y < -0.9999 {
        // The shortest-arc rotation to +Y is singular at −Y.
        return simd_normalize(n + SIMD3<Float>(0.02, 0, 0))
    }
    return n
}

/// Convert a model op into a GPU-READY op. All frame-uniform math that the Metal
/// warp functions used to redo every march step — axis normalization, the `max()`
/// floor clamps, squared radii, `π/N`, `log(scale)` — runs when that slot's
/// inputs change or when the slot is first used.
/// The GPU functions then just read the precomputed scalars (see `SpaceWarpOp` in
/// ShaderTypes.h). Field meanings become precomputed/type-specific:
///   • axisX/Y/Z = normalized axis (twist/bend/ripple/kaleidoscope/tube fold/rotate),
///          raw vector (offset fold offset · move offset · inversion centre),
///          tiling per-axis cell edge · box fold per-axis limit · mirror per-axis share
///   • Mandelbox Step axisX = fixed radius² · Compression Shells axisX/Y = flat core, slope divisor
///   • Scale Repeat axisX = log(initial radius) · Spiral Repeat axis = unit axis × initial radius
///   • Rotate p1/p2 = cos/sin of its angle
///   • Coxeter / Icosahedral Space Cut axisZ = user-authored vertical source angle (radians)
///   • p1 = boxFold L · sphereFold/circle minR² · inversion R² · kaleido seg(π/N)
///          · ripple freq · shells spacing · scaleRepeat log(scale)
///   • p2 = sphereFold/circle maxR² · kaleido rotation (radians) · shells offset (distance)
///          · scaleRepeat zoom phase (fraction) · tiling mirror-cells flag
/// The clamps MUST stay byte-for-byte identical to the (now-removed) GPU clamps.
private func precomputedGPUOp(from v: WarpBakeInputs) -> SpaceWarpOp {
    let n = spaceWarpUnitAxis(v.axis, for: v.kind)
    var p1 = v.p1
    var p2 = v.p2
    switch v.kind {
    case .twist:
        p2 = v.p2 > 0.5 ? -1 : 1                                // handedness of the rotation
    case .vortex, .rotate4D:
        p1 = max(v.p1, 0.05)                                    // the packer writes 4D Rotate's p2 from its angle
    case .mobius:
        p1 = max(v.p1, 0.05)
        // Half the twist, so one sine covers −180°…180° with a cosine ≥ 0.
        p2 = sinf(min(max(v.p2, -180), 180) * (.pi / 360))
    case .ringWrap:
        let copies = max(v.p1.rounded(), 1)
        p1 = 2 * .pi / copies                                   // cell angle
        // Chord ÷ arc across the widest gap inside a cell. See warpRingWrap.
        let half = min(p1, .pi) / 2
        let chord = sinf(half) / half
        p2 = 2 / (chord * chord)
    case .pinchBulge:
        // The centre is a position, so preserve its magnitude.
        return SpaceWarpOp(type: v.type, strength: 0, p1: max(v.p1, 0.05), p2: 0,
                           axisX: v.axis.x, axisY: v.axis.y, axisZ: v.axis.z, groupControl: 0)
    case .helicalRepeat:
        p1 = max(v.p1, 0.05)
        p2 = max(v.p2, 0)
    case .juliaStep:
        break // The real and imaginary offsets are passed through unchanged.
    case .mandelbulbStep:
        // Bailout is compared squared; the Julia constant is a raw vector.
        let bailout = max(v.p1, 1.5)
        return SpaceWarpOp(type: v.type, strength: 0, p1: bailout * bailout, p2: v.p2 > 0.5 ? 1 : 0,
                           axisX: v.axis.x, axisY: v.axis.y, axisZ: v.axis.z, groupControl: 0)
    case .bend, .planeFold, .mengerFold, .scale, .rotate:
        break                  // axis pre-normalized at top; planeFold p1 = plane distance;
                               // mengerFold uses no fields; scale reads strength as the factor;
                               // the packer writes Rotate's cos/sin from its angle (strength)
    case .mirror:
        // Per-axis share of the fold, in the axis fields.
        let fold = simd_clamp(v.axis, .zero, .one)
        return SpaceWarpOp(type: v.type, strength: 0, p1: p1, p2: p2,
                           axisX: fold.x, axisY: fold.y, axisZ: fold.z, groupControl: 0)
    case .tiling:
        // Per-axis cell edge = size × proportion, in the axis fields. A
        // proportion dragged to (near) zero switches that axis's repeat off.
        p1 = max(v.p1, 0.05)                                    // cell size
        func edge(_ proportion: Float) -> Float {
            proportion < 0.05 ? 0 : max(p1 * proportion, 0.05)
        }
        return SpaceWarpOp(type: v.type, strength: 0, p1: p1, p2: v.p2 > 0.5 ? 1 : 0,   // mirror cells
                           axisX: edge(v.axis.x), axisY: edge(v.axis.y), axisZ: edge(v.axis.z),
                           groupControl: 0)
    case .offsetFold, .translate:
        // The axis is a RAW translation (crease centre / shift), NOT a
        // normalized direction — return it unchanged, bypassing the normalize below.
        return SpaceWarpOp(type: v.type, strength: 0, p1: v.p1, p2: v.p2,
                           axisX: v.axis.x, axisY: v.axis.y, axisZ: v.axis.z, groupControl: 0)
    case .mandelboxStep:
        p1 = max(v.p1, 0.01)                                    // box-fold limit
        let fixedR = max(v.axis.x, 0.05)
        let minR = min(max(v.p2, 0.01), 0.99 * fixedR)
        return SpaceWarpOp(type: v.type, strength: 0, p1: p1, p2: minR * minR,   // min radius²
                           axisX: fixedR * fixedR, axisY: 0, axisZ: 0, groupControl: 0)
    case .ripple:
        p1 = max(v.p1, 0.01)                                     // freq
        p2 = v.ripplePhaseRadians
    case .boxFold:
        p1 = max(v.p1, 0.01)                                     // fold limit L
        // Per-axis limit = L × proportion, in the axis fields.
        let limit = simd_max(p1 * v.axis, SIMD3<Float>(repeating: 0.01))
        return SpaceWarpOp(type: v.type, strength: 0, p1: p1, p2: p2,
                           axisX: limit.x, axisY: limit.y, axisZ: limit.z, groupControl: 0)
    case .sphereFold, .circle:
        let minimum: Float = v.kind == .sphereFold ? 0.01 : 0.05
        let minR = max(v.p1, minimum)
        let maxR = max(v.p2, minR + minimum)
        p1 = minR * minR
        p2 = maxR * maxR
    case .inversion:
        // The axis is the sphere's RAW centre, not a direction.
        let r = max(v.p1, 0.05)
        return SpaceWarpOp(type: v.type, strength: 0, p1: r * r, p2: v.p2,   // R²
                           axisX: v.axis.x, axisY: v.axis.y, axisZ: v.axis.z, groupControl: 0)
    case .kaleidoscope:
        let segments = max(v.p1.rounded(), 2); p1 = Float.pi / segments   // seg
        p2 = v.p2 * (.pi / 180)                                  // wedge rotation
    case .shells:
        p1 = max(v.p1, 0.1)                                      // spacing d
        p2 = (v.p2 - v.p2.rounded(.down)) * p1                   // offset: fraction of d → distance
    case .compressionShells:
        p1 = max(v.p1, 0.1)                                      // outer radius R
        p2 = min(max(v.p2, 0.02), 0.12)                          // relative half-width w
        // Flat share of each region, and the divisor that keeps the shoulder's
        // steepest slope at `strength` (smoothstep peaks at 1.5 / shoulder width).
        let core = min(max(v.axis.x, 0.05), 0.95)
        return SpaceWarpOp(type: v.type, strength: 0, p1: p1, p2: p2,
                           axisX: core, axisY: 1.5 / (1 - core), axisZ: 0, groupControl: 0)
    case .scaleRepeat, .spiralRepeat:
        p1 = logf(max(v.p1, 1.1))                                // log(scale), float-precision (matches GPU log)
        p2 = v.p2 - v.p2.rounded(.down)                          // zoom phase: fraction of one octave
        if v.kind == .scaleRepeat {
            // The initial radius moves the ring edges. At 1 its log is exactly 0.
            return SpaceWarpOp(type: v.type, strength: 0, p1: p1, p2: p2,
                               axisX: logf(max(v.axis.x, 0.05)), axisY: 0, axisZ: 0, groupControl: 0)
        }
        // Every slot is taken, so the axis carries the initial radius as its length.
        let sized = n * max(v.p3, 0.05)
        return SpaceWarpOp(type: v.type, strength: 0, p1: p1, p2: p2,
                           axisX: sized.x, axisY: sized.y, axisZ: sized.z, groupControl: 0)
    case .coxeter, .icosahedralCut:
        // The Icosahedral Space Cut bakes axis = 0; it is spherical, so size is unused.
        let size = v.axis.y > 0 ? v.axis.y : 1
        let mirrors = coxeterHoneycombMirrors(p: v.p1, q: v.p2, r: v.axis.x, size: size)
            ?? coxeterMirrors(p: v.p1, q: v.p2, size: size)
        return SpaceWarpOp(type: v.type, strength: 0,
                           p1: mirrors.p1, p2: mirrors.p2,
                           axisX: mirrors.axisX, axisY: mirrors.axisY,
                           axisZ: 0, groupControl: 0)
    }
    return SpaceWarpOp(type: v.type, strength: 0, p1: p1, p2: p2,
                       axisX: n.x, axisY: n.y, axisZ: n.z, groupControl: 0)
}

/// Fit `ops` inside the GPU ABI cap WITHOUT slicing a repeat group across the
/// boundary: the shader clamps a group's length to the remaining slots, so a
/// 3-op group truncated at the cap runs as 1 op × iterations — a different
/// fractal than authored. Over-capacity trailing ops (whole trailing groups)
/// are dropped with a console warning instead of failing silently.
func spaceWarpOpsFittingGPUCap(_ ops: [SpaceWarpOpValue]) -> [SpaceWarpOpValue] {
    // The cap counts slots: a general Möbius step takes two.
    let cap = Int(kMaxSpaceWarpOps)
    guard ops.packedSlotTotal > cap else { return ops }
    var index = 0
    var slots = 0
    while index < ops.count {
        var end = index + 1
        if let groupID = ops[index].groupID {
            while end < ops.count, ops[end].groupID == groupID { end += 1 }
        }
        let width = ops[index..<end].reduce(0) { $0 + $1.packedSlotCount }
        if slots + width > cap { break }   // a whole step or group doesn't fit → stop before it
        slots += width
        index = end
    }
    print("⚠️ Space-warp stack exceeds GPU capacity (\(ops.packedSlotTotal) slots > \(cap)); dropped \(ops.count - index) trailing op(s), keeping repeat groups intact.")
    return Array(ops.prefix(index))
}

extension Array where Element == SpaceWarpOpValue {
    /// GPU slots the whole stack would occupy, disabled steps included.
    var packedSlotTotal: Int { reduce(0) { $0 + $1.packedSlotCount } }
}

/// The two packed slots of a general Möbius step. See SpaceWarpOp in ShaderTypes.h.
func packedMobiusGeneral(_ op: SpaceWarpOpValue) -> (SpaceWarpOp, SpaceWarpOp) {
    let value = op.general ?? SpaceWarpMobiusValue()
    func finite(_ v: SIMD3<Float>) -> SIMD3<Float> {
        v.x.isFinite && v.y.isFinite && v.z.isFinite ? v : .zero
    }
    let scale = value.packedScale
    let radius = value.packedRadius
    // Q carries the rotation and the size of the scale: |Q|² = |scale|.
    let q = value.packedRotation.vector * Double(abs(scale)).squareRoot()
    let centre = value.packedCentre, move = finite(value.move)
    var flags = Int32(kSpaceWarpWideHead)
    if value.inverts { flags |= Int32(kSpaceWarpMobiusInvert) }
    if value.inverts && value.limitsStretch { flags |= Int32(kSpaceWarpMobiusLimit) }
    let head = SpaceWarpOp(type: SpaceWarpKind.mobius.rawValue,
                           strength: (scale < 0 ? -1 : 1) * (value.inverts ? radius * radius : 1),
                           p1: op.effectiveStepSafety, p2: Float(q.w),
                           axisX: centre.x, axisY: centre.y, axisZ: centre.z, groupControl: flags)
    let tail = SpaceWarpOp(type: SpaceWarpKind.mobius.rawValue,
                           strength: Float(q.x), p1: Float(q.y), p2: Float(q.z),
                           axisX: move.x, axisY: move.y, axisZ: move.z,
                           groupControl: Int32(kSpaceWarpWideTail))
    return (head, tail)
}

/// Bit set by `spaceWarpTypeMask` when any enabled op belongs to a repeat group
/// (`kWarpTypeMaskGroupBit` in ShaderConfig.h).
let kSpaceWarpTypeMaskGroupBit: Int32 = 31

/// FC_WARP_TYPE_MASK for an AUTHORED stack: bit `type` for every enabled op of a
/// known type, plus the group bit when any enabled op is grouped.
/// Deliberately a function of type / enabled / grouping only — never of slider
/// or audio-driven values — so live edits and music modulation cannot change the
/// pipeline key. The packer only drops or fuses ops, so every packed stack is
/// covered by its authored mask (asserted in `cSpaceWarpStack`).
func spaceWarpTypeMask(_ ops: [SpaceWarpOpValue]) -> Int32 {
    var mask: Int32 = 0
    for op in ops where op.isEffectivelyEnabled {
        if SpaceWarpKind(rawValue: op.type) != nil { mask |= 1 << op.type }
        if op.groupID != nil { mask |= 1 << kSpaceWarpTypeMaskGroupBit }
    }
    return mask
}

/// The mask the shader would need to execute `stack` exactly as packed.
func spaceWarpTypeMask(packed stack: SpaceWarpStack) -> Int32 {
    var stack = stack
    let count = min(Int(stack.count), Int(kMaxSpaceWarpOps))
    var mask: Int32 = 0
    withUnsafePointer(to: &stack.ops) { tuplePtr in
        tuplePtr.withMemoryRebound(to: SpaceWarpOp.self, capacity: Int(kMaxSpaceWarpOps)) { base in
            for index in 0..<count {
                if SpaceWarpKind(rawValue: base[index].type) != nil { mask |= 1 << base[index].type }
                if base[index].groupControl & Int32(kSpaceWarpGroupMask) != 0 { mask |= 1 << kSpaceWarpTypeMaskGroupBit }
            }
        }
    }
    return mask
}

/// Locates an authored modulation target after simplifying the GPU stack.
struct PackedWarpSlots: Equatable, Sendable {
    // One byte per authored slot. Zero means omitted. The low three bits
    // hold the GPU index and the remaining bits encode the operation kind.
    private var entries: UInt64 = 0

    mutating func record(_ kind: SpaceWarpKind, source: Int, packed: Int) {
        let entry = (UInt64(kind.rawValue + 1) << 3) | UInt64(packed)
        entries |= entry << (8 * source)
    }

    subscript(source: Int) -> (index: Int, kind: SpaceWarpKind)? {
        let entry = (entries >> (8 * source)) & 0xff
        guard let kind = SpaceWarpKind(rawValue: Int32(entry >> 3) - 1) else { return nil }
        return (Int(entry & 7), kind)
    }
}

/// Reuses each authored slot's derived operands across slider and audio edits.
/// The retained indices and group headers always follow the effective values of
/// the current frame. Baked slots are bounded by the GPU capacity.
struct SpaceWarpStackPacker {
    private struct BakedSlot {
        let inputs: WarpBakeInputs
        let op: SpaceWarpOp

        init(_ inputs: WarpBakeInputs, previous: Self?) {
            self.inputs = inputs
            if inputs.type == SpaceWarpKind.ripple.rawValue, let previous,
               inputs.matchesExceptP2(previous.inputs) {
                // Scrubbing phase leaves the normalized axis and frequency intact.
                var ripple = previous.op
                ripple.p2 = inputs.ripplePhaseRadians
                op = ripple
            } else {
                op = precomputedGPUOp(from: inputs)
            }
        }
    }

    private var bakedSlots: [BakedSlot?] = []
    private var retained: [Int] = []
    private(set) var packedSlotMap = PackedWarpSlots()

    /// `fusing` packs each run of Rotate, Scale and Move as its one equivalent
    /// similarity, leaving the steps in `pinned` as authored. The app never
    /// passes it: tests use it to measure the rewrite against the shader.
    mutating func pack(_ authored: [SpaceWarpOpValue], fusing: Bool = false,
                       pinned: Set<UUID> = []) -> SpaceWarpStack {
        let ops = fusing ? SpaceWarpStackSimplifier.fusingSimilarityRuns(authored, pinned: pinned) : authored
        let maxN = Int(kMaxSpaceWarpOps)
        packedSlotMap = PackedWarpSlots()
        var stack = SpaceWarpStack()
        SpaceWarpStackSimplifier.collectIndices(in: ops, enabledOnly: true, into: &retained)
        if retained.reduce(0, { $0 + ops[$1].packedSlotCount }) > maxN {
            let fitting = spaceWarpOpsFittingGPUCap(retained.map { ops[$0] })
            retained.removeLast(retained.count - fitting.count)
        }
        guard !retained.isEmpty else { return stack }
        if bakedSlots.isEmpty {
            bakedSlots = Array(repeating: nil, count: maxN)
        }

        // `cursor` is the next free GPU slot. A general Möbius step takes two.
        var cursor = 0
        withUnsafeMutablePointer(to: &stack.ops) { tuple in
            tuple.withMemoryRebound(to: SpaceWarpOp.self, capacity: maxN) { base in
                var groupStart = 0
                var previousGroup: UUID?
                for source in retained {
                    let value = ops[source]
                    let i = cursor
                    if source < maxN { packedSlotMap.record(value.kind, source: source, packed: i) }
                    if value.isGeneralMobius {
                        (base[i], base[i + 1]) = packedMobiusGeneral(value)
                    } else {
                        let inputs = WarpBakeInputs(value)
                        let previous = source < maxN ? bakedSlots[source] : nil
                        if let slot = previous, slot.inputs == inputs {
                            base[i] = slot.op
                        } else {
                            let baked = BakedSlot(inputs, previous: previous)
                            if source < maxN {
                                bakedSlots[source] = baked
                            }
                            base[i] = baked.op
                        }
                        base[i].strength = value.strength
                        switch value.type {
                        case SpaceWarpKind.coxeter.rawValue, SpaceWarpKind.icosahedralCut.rawValue:
                            base[i].axisZ = value.axis.z
                        case SpaceWarpKind.rotate.rawValue:
                            let angle = value.strength * (.pi / 180)
                            base[i].p1 = cosf(angle)
                            base[i].p2 = sinf(angle)
                        case SpaceWarpKind.mobius.rawValue:
                            // The unit axis carries Step Safety in its length.
                            let length = 1 + value.effectiveStepSafety
                            base[i].axisX *= length
                            base[i].axisY *= length
                            base[i].axisZ *= length
                        case SpaceWarpKind.rotate4D.rawValue:
                            // Half angles repeat with opposite signs every turn, and
                            // both signs give the same map. Keep the cosine positive,
                            // so the shader can recover it from the sine.
                            let half = value.strength * (.pi / 360)
                            base[i].p2 = cosf(half) < 0 ? -sinf(half) : sinf(half)
                        default:
                            break
                        }
                    }
                    // A group's length counts slots, and its header is OR-ed in
                    // so a general step's own flags survive.
                    let width = Int32(value.packedSlotCount)
                    if let id = value.groupID {
                        if id == previousGroup {
                            base[groupStart].groupControl += width
                        } else {
                            groupStart = i
                            let feedback = value.effectiveGroupMode == .mandelboxRecurrence
                                ? Int(kSpaceWarpGroupMandelboxFeedback) : 0
                            let passes = value.effectiveGroupIterations << Int(kSpaceWarpGroupIterationShift)
                            base[i].groupControl |= Int32(feedback | passes) | width
                        }
                    }
                    previousGroup = value.groupID
                    cursor += Int(width)
                }
            }
        }
        stack.count = Int32(cursor)
        assert(spaceWarpTypeMask(packed: stack) & ~spaceWarpTypeMask(ops) == 0,
               "packed space-warp stack uses an op type or group missing from its FC_WARP_TYPE_MASK")
        return stack
    }
}

/// One-shot packing for callers without a persistent render-settings cache.
func cSpaceWarpStack(from ops: [SpaceWarpOpValue],
                     fusing: Bool = false) -> SpaceWarpStack {
    var packer = SpaceWarpStackPacker()
    return packer.pack(ops, fusing: fusing)
}

/// GPU mirror data for the rank-3 Coxeter group [p,q] (see `warpCoxeterFold`).
/// Mirrors 0 and 1 are planes through the origin meeting at π/p:
///   n0 = (1, 0, 0) [implicit in the shader], n1 = (−cos π/p, sin π/p, 0) → p1, p2.
/// The third mirror meets mirror 1 at π/q and mirror 0 at π/2; its form depends
/// on the geometry, and the sign of `axisY` tells the shader which one it is:
/// - spherical (1/p+1/q > 1/2): plane through the origin,
///   n2 = (0, −cos(π/q)/sin(π/p), √(1−a²)) → (axisX, axisY > 0).
/// - Euclidean (= 1/2): the offset plane y = size → (axisX = size, axisY = 0).
/// - hyperbolic (< 1/2): Knighty's Poincaré-ball mirror, a sphere centred
///   (0, c, 0) with radius r, orthogonal to the ball of radius `size`
///   (c² = r² + size²) and at π/q to mirror 1 (c·sin π/p = r·cos π/q)
///   → (axisX = c, axisY = −r).
/// Spherical groups are scale-free, so `size` doesn't affect them.
struct CoxeterMirrorData: Equatable {
    let p1: Float
    let p2: Float
    let axisX: Float
    let axisY: Float
}

func coxeterMirrors(p: Float, q: Float, size: Float = 1) -> CoxeterMirrorData {
    let size = max(size, 0.01)
    let sp = sinf(Float.pi / p)
    let cp = cosf(Float.pi / p)
    let cq = cosf(Float.pi / q)
    let excess = 1 / p + 1 / q - 0.5
    if excess > 1e-4 {
        let a = -cq / sp
        let b = sqrtf(max(1 - a * a, 0))
        return CoxeterMirrorData(p1: -cp, p2: sp, axisX: a, axisY: b)
    }
    if excess > -1e-4 {
        return CoxeterMirrorData(p1: -cp, p2: sp, axisX: size, axisY: 0)
    }
    let denominator = sqrtf(cq * cq - sp * sp)
    return CoxeterMirrorData(p1: -cp, p2: sp,
                             axisX: size * cq / denominator, axisY: -size * sp / denominator)
}

/// Fixed fold passes for a spherical [p,q] group, read from its packed mirrors
/// exactly as `coxeterSphericalPasses` in FractalCommon.h reads them (cp = −p1,
/// cq = −axisX · p2). Keep the two in step; `CoxeterFoldPassTests` checks this
/// one against folding sample points from every chamber.
func coxeterSphericalPasses(_ mirrors: CoxeterMirrorData) -> Int {
    let cp = -mirrors.p1
    let cq = -mirrors.axisX * mirrors.p2
    if min(cp, cq) < 0.25 {
        let c = max(cp, cq)
        return c < 0.25 ? 1 : c < 0.76 ? 2 : c < 0.88 ? 3 : 4
    }
    return max(cp, cq) > 0.76 ? 5 : 3
}

/// GPU mirror data for the rank-4 Coxeter group [p,q,r]: the {p,q,r} honeycomb
/// in Knighty's Poincaré-ball form. One {p,q} cell is centred on the origin, so
/// its three mirrors are the polyhedral [p,q] planes through the origin, and the
/// fourth mirror faces the cell's face centre along z: orthogonal to mirrors 0
/// and 1, at π/r to mirror 2.
/// - Euclidean (cos π/r = n2.z, e.g. {4,3,4}): the plane z = size.
/// - hyperbolic (cos π/r > n2.z, e.g. {4,3,5}, {5,3,4}, {5,3,5}, {3,5,3}): a
///   sphere centred (0, 0, D) with radius R, orthogonal to the ball of radius
///   `size` (D² = R² + size²) and at π/r to mirror 2 (n2.z·D = R·cos π/r).
/// Packed with p2 = n2.y, which is negative only here (rank 3 packs sin π/p):
/// (p1 = n1.x, p2 = n2.y, axisX = D or the plane height, axisY = R or 0).
/// Nil when {p,q} isn't polyhedral, r < 3, or {p,q,r} is a finite 4D polytope
/// (spherical), which this fold doesn't build.
func coxeterHoneycombMirrors(p: Float, q: Float, r: Float, size: Float = 1) -> CoxeterMirrorData? {
    guard r >= 3, p >= 3, q >= 3, 1 / p + 1 / q - 0.5 > 1e-4 else { return nil }
    let size = max(size, 0.01)
    let sp = sinf(Float.pi / p)
    let cp = cosf(Float.pi / p)
    let a = -cosf(Float.pi / q) / sp
    let b = sqrtf(max(1 - a * a, 0))
    let cr = cosf(Float.pi / r)
    if b > cr + 1e-4 { return nil }
    if b > cr - 1e-4 {
        return CoxeterMirrorData(p1: -cp, p2: a, axisX: size, axisY: 0)
    }
    let d = 1 / sqrtf(1 - (b * b) / (cr * cr))
    return CoxeterMirrorData(p1: -cp, p2: a, axisX: size * d, axisY: size * b * d / cr)
}

/// Honeycomb orders r (3…8) that make {p,q,r} a Euclidean or hyperbolic honeycomb.
func coxeterHoneycombOrders(p: Int, q: Int) -> [Int] {
    (3...8).filter { coxeterHoneycombMirrors(p: Float(p), q: Float(q), r: Float($0)) != nil }
}

/// Name of the {p,q,r} honeycomb's geometry, or nil when it isn't one we build.
func coxeterHoneycombName(p: Int, q: Int, r: Int) -> String? {
    guard let m = coxeterHoneycombMirrors(p: Float(p), q: Float(q), r: Float(r)) else { return nil }
    return m.axisY == 0 ? "Euclidean Honeycomb" : "Hyperbolic Honeycomb"
}

/// Traditional name for the rank-3 Coxeter group [p,q] (Schläfli {p,q}). Spherical
/// (1/p+1/q > 1/2) names the polyhedral families; = 1/2 is Euclidean, < 1/2 hyperbolic.
func coxeterSymmetryName(p: Int, q: Int) -> String {
    let recip = 1.0 / Double(p) + 1.0 / Double(q)
    if recip > 0.5 + 1e-9 {
        if p == 2 || q == 2 { return "Dihedral" }
        switch Set([p, q]) {
        case [3]:    return "Tetrahedral"
        case [3, 4]: return "Octahedral"
        case [3, 5]: return "Icosahedral"
        default:     return "Spherical"
        }
    } else if abs(recip - 0.5) < 1e-9 {
        return "Euclidean"
    } else {
        return "Hyperbolic"
    }
}
