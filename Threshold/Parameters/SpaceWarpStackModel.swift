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
/// switch + `warp<Name>` functions in Shaders.metal, and stay below
/// `kSpaceWarpTypeMaskGroupBit` (31): each raw value is a bit of FC_WARP_TYPE_MASK.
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
    case parallelepiped = 28 // shear the cube into a parallelepiped; optional skewed-lattice repeat
    case rgbMatrix = 29      // colour-matrix map: hue turn about the grey diagonal, saturation, R/G/B gains
    case tensor = 30         // symmetric stretch tensor: three principal stretches in an aimed frame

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
    var strengthRange: ClosedRange<Float> { descriptor.strengthRange }
    var params: [WarpParamSpec] { descriptor.params }
    var toggle: WarpToggleSpec? { descriptor.toggle }
    var sourceAngle: WarpAngleSpec? { descriptor.sourceAngle }
    var tagline: String { descriptor.tagline.localizedDisplay }
    var family: WarpFamily { descriptor.family }

    /// Preserve the same units and iteration count in the editor and quick controls.
    var strengthFormat: ((Float) -> String)? {
        switch self {
        case .juliaStep: return { String(format: "%.0f", $0.rounded()) }
        case .vortex, .spiralRepeat, .helicalRepeat: return { String(format: "%.0f°", $0) }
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
        case .strength, .param1, .param2:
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
        case .scaleRepeat:  return "p ↦ p · s^(−⌊log_s|p| − φ⌋ − φ)   — map |p| into the base octave [1, s); the phase φ zooms through one octave and loops"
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
        case .spiralRepeat: return "k = ⌊logₛ|p| − Phase⌋ + Phase. Rotate p by k · Turn, then multiply by s⁻ᵏ."
        case .juliaStep:    return "(x, y) ↦ (x² − y² + Real, 2xy + Imaginary). Keep z fixed. Stop when the XY radius exceeds 4."
        case .pinchBulge:   return "q = p − Centre, t = max(0, 1 − |q| / Radius). Map p to p − Amount · t² · q."
        case .mandelbulbStep: return "z ↦ zⁿ + p₀: radius rⁿ, both angles × n (Julia: + C instead of p₀). Points past the Bailout radius stay put."
        case .helicalRepeat: return "k = ⌊y / Rise + ½⌋. Subtract k · Rise from y, turn by −k · Turn about Y, then subtract Orbit Radius from x."
        case .parallelepiped: return "p ↦ mix(p, S⁻¹p, amount),  S = [1 tan XY tan XZ; 0 1 tan YZ; 0 0 1]   — a cube becomes a parallelepiped; Cell Size repeats the skewed cells"
        case .rgbMatrix:    return "p ↦ mix(p, G · (P + s·cos h·Q + s·sin h·[n]ₓ) p, amount),  n = (1,1,1)/√3, P = nnᵀ, Q = I − P, G = diag(R, G, B)   — the RGB colour matrix applied to space"
        case .tensor:       return "p ↦ mix(p, R Λ Rᵀ p, amount),  Λ = diag(stretch 1, 2, 3),  R = turn about Y · tilt about X   — a symmetric (stretch) tensor"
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

    var displayName: String {
        switch self {
        case .strength: return "Strength"
        case .param1:   return "Param 1"
        case .param2:   return "Param 2"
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
    /// kind that needs another scalar and has no direction to aim.
    let slot: Int
    let label: String
    let icon: String
    let range: ClosedRange<Float>
    let defaultValue: Float
    var id: Int { slot }
    var field: SpaceWarpField {
        switch slot {
        case 1: return .param1
        case 2: return .param2
        case 3: return .axisX
        case 4: return .axisY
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
    case linear      = "Matrices & Tensors"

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
        for spec in params where spec.slot >= 3 { seedAxis[spec.slot - 3] = spec.defaultValue }
        self.defaultAxis = seedAxis
        self.axisRange = axisRange
        self.defaultStrength = defaultStrength; self.strengthRange = strengthRange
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
        WarpDescriptor(.compressionShells, "Compression Shells", icon: "circle.hexagongrid",
                       family: .spherical, tagline: "Alternate positive and negative scale regions",
                       amountLabel: "Compression",
                       defaultStrength: 0.7, strengthRange: 0.0...1.5,
                       params: [
                           WarpParamSpec(slot: 1, label: "Outer Radius", icon: "circle", range: 0.1...4.0, defaultValue: 1.0),
                           WarpParamSpec(slot: 2, label: "Region Width", icon: "arrow.left.and.right", range: 0.02...0.12, defaultValue: 0.08),
                           WarpParamSpec(slot: 3, label: "Flat Core", icon: "circle.dashed", range: 0.1...0.9, defaultValue: 0.5),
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
                       family: .selfSimilar, tagline: "Self-similar copies at growing scale",
                       params: [WarpParamSpec(slot: 1, label: "Scale Factor", icon: "infinity", range: 1.1...4.0, defaultValue: 2.0),
                                WarpParamSpec(slot: 2, label: "Zoom Phase", icon: "arrow.up.left.and.arrow.down.right", range: 0.0...1.0, defaultValue: 0)],
                       gpuApplyFn: "warpScaleRepeat", gpuDEScaleFn: "warpScaleRepeatDEScale",
                       blurb: "Repeats the fractal self-similarly at exponentially GROWING scales (log-radial Droste) — each ring ×Scale-Factor bigger than the last, an infinite-zoom nesting. Zoom Phase slides through one octave and lands back where it started, so sweeping it is an endless zoom. Contrast: Shells repeat at a FIXED spacing; this one grows."),
        WarpDescriptor(.spiralRepeat, "Spiral Repeat", icon: "arrow.triangle.2.circlepath",
                       family: .selfSimilar, tagline: "Turn each nested copy as its size changes",
                       amountLabel: "Turn per Copy", usesAxis: true, defaultAxis: SIMD3<Float>(0, 0, 1),
                       defaultStrength: 25, strengthRange: -180...180,
                       params: [WarpParamSpec(slot: 1, label: "Scale Factor", icon: "infinity", range: 1.1...4, defaultValue: 1.6),
                                WarpParamSpec(slot: 2, label: "Zoom Phase", icon: "arrow.up.left.and.arrow.down.right", range: 0...1, defaultValue: 0)],
                       gpuApplyFn: "warpSpiralRepeat", gpuDEScaleFn: "warpSpiralRepeatDEScale",
                       blurb: "Each concentric band samples the same shape at a new scale and angle. Set the turn to zero for ordinary Scale Repeat. Try a box, then turn successive copies to make the corners trace a spiral. Zoom Phase travels through one complete cycle."),
        WarpDescriptor(.helicalRepeat, "Helical Repeat", icon: "stairs",
                       family: .selfSimilar, tagline: "Stack copies up a spiral staircase",
                       amountLabel: "Turn per Layer", defaultStrength: 60, strengthRange: -180...180,
                       params: [WarpParamSpec(slot: 1, label: "Rise", icon: "arrow.up.and.down", range: 0.05...6, defaultValue: 1.2),
                                WarpParamSpec(slot: 2, label: "Orbit Radius", icon: "circle.dashed", range: 0...4, defaultValue: 1)],
                       gpuApplyFn: "warpHelicalRepeat",
                       blurb: "Each layer places the shape one rise higher and turns it around Y. A 60° turn makes six layers per revolution. Orbit Radius moves the copies away from the axis. Increase Rise if the layer boundaries cut through the shape."),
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
                       gpuApplyFn: "warpTwist",
                       blurb: "Rotates space progressively along an axis. Reverse Twist changes the handedness of the spiral."),
        WarpDescriptor(.bend, "Bend", icon: "wind",
                       family: .distortion, tagline: "Bow space around an axis",
                       amountLabel: "Bend", usesAxis: true, defaultStrength: 0.6,
                       gpuApplyFn: "warpBend",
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
        // ── Matrices & Tensors (linear maps) ────────────────────────────────
        WarpDescriptor(.parallelepiped, "Parallelepiped", icon: "rhombus",
                       family: .linear, tagline: "Lean the cube into a parallelepiped",
                       defaultStrength: 1.0, strengthRange: 0.0...1.0,
                       params: [WarpParamSpec(slot: 3, label: "Skew XY (°)", icon: "rhombus", range: -75...75, defaultValue: 25),
                                WarpParamSpec(slot: 4, label: "Skew XZ (°)", icon: "rhombus", range: -75...75, defaultValue: 0),
                                WarpParamSpec(slot: 5, label: "Skew YZ (°)", icon: "rhombus", range: -75...75, defaultValue: 15),
                                WarpParamSpec(slot: 1, label: "Cell Size", icon: "grid", range: 0...6, defaultValue: 0)],
                       gpuApplyFn: "warpParallelepiped", gpuDEScaleFn: "warpParallelepipedDEScale",
                       blurb: "Shears space so the edges of a cube lean over and it becomes a parallelepiped: Skew XY tilts the Y edge toward X, Skew XZ and Skew YZ tilt the Z edge toward X and Y. Raise Cell Size above zero to repeat the shape in a skewed lattice whose cells are parallelepipeds (an oblique crystal). Contrast: Tiling repeats in square cells; Tensor stretches without shearing."),
        WarpDescriptor(.rgbMatrix, "RGB Matrix", icon: "paintpalette",
                       family: .linear, tagline: "Mix X, Y and Z like red, green and blue",
                       defaultStrength: 1.0, strengthRange: 0.0...1.0,
                       params: [WarpParamSpec(slot: 1, label: "Hue Turn (°)", icon: "paintpalette", range: -180...180, defaultValue: 60),
                                WarpParamSpec(slot: 2, label: "Saturation", icon: "drop", range: 0...3, defaultValue: 1),
                                WarpParamSpec(slot: 3, label: "Red Gain", icon: "r.circle", range: 0.1...3, defaultValue: 1.2),
                                WarpParamSpec(slot: 4, label: "Green Gain", icon: "g.circle", range: 0.1...3, defaultValue: 1.0),
                                WarpParamSpec(slot: 5, label: "Blue Gain", icon: "b.circle", range: 0.1...3, defaultValue: 0.8)],
                       gpuApplyFn: "warpRGBMatrix", gpuDEScaleFn: "warpRGBMatrixDEScale",
                       blurb: "Treats X, Y and Z as the red, green and blue channels and applies a colour-correction matrix to space. Hue Turn rotates everything about the grey diagonal (1, 1, 1), Saturation stretches or squashes space away from that diagonal (0 collapses it onto the line), and the Red, Green and Blue gains scale each axis. Contrast: Rotate turns about any axis you aim; this always turns about the grey diagonal and can also scale."),
        WarpDescriptor(.tensor, "Tensor", icon: "tablecells",
                       family: .linear, tagline: "Stretch along three perpendicular axes",
                       defaultStrength: 1.0, strengthRange: 0.0...1.0,
                       params: [WarpParamSpec(slot: 3, label: "Stretch 1", icon: "arrow.left.and.right", range: 0.1...3, defaultValue: 1.6),
                                WarpParamSpec(slot: 4, label: "Stretch 2", icon: "arrow.up.and.down", range: 0.1...3, defaultValue: 1.0),
                                WarpParamSpec(slot: 5, label: "Stretch 3", icon: "arrow.up.left.and.arrow.down.right", range: 0.1...3, defaultValue: 0.6),
                                WarpParamSpec(slot: 1, label: "Turn (°)", icon: "rotate.3d", range: -180...180, defaultValue: 30),
                                WarpParamSpec(slot: 2, label: "Tilt (°)", icon: "angle", range: -90...90, defaultValue: 20)],
                       gpuApplyFn: "warpTensor", gpuDEScaleFn: "warpTensorDEScale",
                       blurb: "Applies a symmetric stretch tensor, the kind used for strain and stress: space scales by Stretch 1, 2 and 3 along three perpendicular principal axes. Turn spins that frame about Y and Tilt leans it about X, so the stretch can point anywhere. Values below 1 squeeze, above 1 stretch. Contrast: Scale is the same in every direction; Parallelepiped shears instead of stretching."),
    ]

    private static let byKind: [SpaceWarpKind: WarpDescriptor] =
        Dictionary(uniqueKeysWithValues: all.map { ($0.kind, $0) })

    static func descriptor(for kind: SpaceWarpKind) -> WarpDescriptor {
        byKind[kind] ?? all[0]
    }

    // MARK: - Seed-aware recipes

    /// Curated motifs. Suggestions vary only the explicitly bounded fields below;
    /// every application still produces ordinary editable ops with fresh UUIDs.
    static let recipes: [WarpRecipe] = [
        WarpRecipe(id: "core.icosahedral-bloom", "Icosahedral Bloom",
                   icon: "hexagon.fill",
                   blurb: "Polyhedral symmetry with a soft sphere-fold core.",
                   compatibleSeeds: [.icosahedron, .dodecahedron, .octahedron],
                   parameterRanges: [
                    .init(operationIndex: 1, field: .strength, range: 0.5...0.7),
                    .init(operationIndex: 2, field: .param1, range: 1.8...2.2),
                   ]) {
            [ warpOp(.icosahedralCut),
              warpOp(.sphereFold, strength: 0.6, p1: 0.5, p2: 1.4),
              warpOp(.scaleRepeat, strength: 1.0, p1: 2.0) ]
        },
        WarpRecipe(id: "core.menger-blocks", "Menger Blocks",
                   icon: "square.grid.3x3.fill",
                   blurb: "Fold, scale and offset for boxy self-similarity.",
                   compatibleSeeds: [.box, .octahedron, .pyramid],
                   recommendedSizeRange: 0.75...1.8,
                   parameterRanges: [
                    .init(operationIndex: 1, field: .strength, range: 2.4...2.8),
                   ]) {
            [ warpOp(.mengerFold),
              warpOp(.scale, strength: 2.6),
              warpOp(.offsetFold, strength: 1.0, axis: SIMD3<Float>(-1, -1, 0)),
              warpOp(.mengerFold) ]
        },
        WarpRecipe(id: "core.kaleido-tunnel", "Kaleido Tunnel",
                   icon: "snowflake",
                   blurb: "A repeating lattice with six-fold symmetry and a slow twist.",
                   compatibleSeeds: [.torus, .capsule, .cylinder, .cone, .hexagonalPrism],
                   parameterRanges: [
                    .init(operationIndex: 0, field: .param1, range: 2.8...3.2),
                    .init(operationIndex: 2, field: .strength, range: 0.3...0.5),
                   ]) {
            [ warpOp(.tiling, strength: 1.0, p1: 3.0),
              warpOp(.kaleidoscope, strength: 1.0, p1: 6.0),
              warpOp(.twist, strength: 0.4, axis: SIMD3<Float>(0, 1, 0)) ]
        },
        WarpRecipe(id: "core.nested-spheres", "Nested Spheres",
                   icon: "circle.circle.fill",
                   blurb: "Turn space inside-out, then repeat the seed in concentric shells.",
                   compatibleSeeds: [.sphere, .torus],
                   parameterRanges: [
                    .init(operationIndex: 0, field: .param1, range: 0.9...1.1),
                    .init(operationIndex: 1, field: .param1, range: 2.8...3.2),
                   ]) {
            [ warpOp(.inversion, strength: 1.0, p1: 1.0),
              warpOp(.shells, strength: 1.0, p1: 3.0),
              warpOp(.mirror, strength: 1.0) ]
        },
        WarpRecipe(id: "core.sierpinski-web", "Sierpinski Web",
                   icon: "triangle.fill",
                   blurb: "Three aimed mirror planes followed by a uniform scale.",
                   compatibleSeeds: [.tetrahedron, .octahedron, .pyramid],
                   recommendedSizeRange: 0.75...1.8,
                   parameterRanges: [
                    .init(operationIndex: 3, field: .strength, range: 1.8...2.2),
                   ]) {
            [ warpOp(.planeFold, strength: 1.0, p1: 0.0, axis: SIMD3<Float>(1, -1, 0)),
              warpOp(.planeFold, strength: 1.0, p1: 0.0, axis: SIMD3<Float>(0, 1, -1)),
              warpOp(.planeFold, strength: 1.0, p1: 0.0, axis: SIMD3<Float>(1, 0, -1)),
              warpOp(.scale, strength: 2.0) ]
        },
    ]

    /// This is an executed-operation budget, not a prediction of GPU milliseconds.
    static let suggestedOperationBudget = 4

    static func suggestedRecipes(for seed: FractalPrimitiveKind, size: Float,
                                 secondarySize: Float? = nil,
                                 eligibleKinds: Set<SpaceWarpKind>,
                                 operationBudget: Int = suggestedOperationBudget) -> [WarpRecipe] {
        recipes.filter {
            $0.suggestedStack(for: seed, size: size, secondarySize: secondarySize, variation: 0,
                             eligibleKinds: eligibleKinds,
                             operationBudget: operationBudget) != nil
        }
    }

    /// A random "Surprise Me" stack (2–4 ops) drawn from a palette weighted toward the
    /// structure-forming folds/repeats so the result reliably looks like *something*.
    /// Params and axes are randomized within each op's valid ranges.
    static let randomPalette: [SpaceWarpKind] = [
            .mirror, .boxFold, .sphereFold, .inversion, .kaleidoscope, .mengerFold,
            .tiling, .scaleRepeat, .shells, .compressionShells, .coxeter, .twist,
            .offsetFold, .circle, .vortex, .spiralRepeat, .pinchBulge, .helicalRepeat,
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

/// A named, curated starting stack.
struct WarpRecipeID: RawRepresentable, Hashable, Codable, Sendable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }
}

struct WarpRecipe: Identifiable, Sendable {
    let id: WarpRecipeID
    let name: String
    let icon: String
    let blurb: String
    let compatibleSeeds: Set<FractalPrimitiveKind>
    /// Primary seed dimension (slot 1) for which this motif is a useful start.
    let recommendedSizeRange: ClosedRange<Float>
    let parameterRanges: [WarpRecipeParameterRange]
    private let build: @Sendable () -> [SpaceWarpOpValue]

    /// Ordered unique requirements are derived from the actual constructed stack,
    /// so a pack author cannot accidentally omit a produced operator from gating.
    var requiredKinds: [SpaceWarpKind] {
        var seen: Set<SpaceWarpKind> = []
        return build().compactMap { op in
            guard let kind = SpaceWarpKind(rawValue: op.type),
                  seen.insert(kind).inserted else { return nil }
            return kind
        }
    }

    init(id: String, _ name: String, icon: String, blurb: String,
         compatibleSeeds: Set<FractalPrimitiveKind> = [],
         recommendedSizeRange: ClosedRange<Float> = 0.75...1.25,
         parameterRanges: [WarpRecipeParameterRange] = [],
         make: @escaping @Sendable () -> [SpaceWarpOpValue]) {
        self.id = WarpRecipeID(rawValue: id)
        self.name = name
        self.icon = icon
        self.blurb = blurb
        self.compatibleSeeds = compatibleSeeds
        self.recommendedSizeRange = recommendedSizeRange
        self.parameterRanges = parameterRanges
        self.build = make
    }

    /// Construction requires an explicit per-kind authorization. Validation uses
    /// each produced op's raw discriminator, so unknown imported kinds fail closed.
    func instantiate(
        ifAllowed isAllowed: (SpaceWarpKind) -> Bool
    ) -> [SpaceWarpOpValue]? {
        let ops = build()
        guard ops.allSatisfy({ op in
            guard let kind = SpaceWarpKind(rawValue: op.type) else { return false }
            return isAllowed(kind)
        }) else { return nil }
        return ops
    }

    /// Keep the motif's order, axes, discrete folds and recurrence intact. Only
    /// authored continuous fields vary; variation zero is the curated default.
    /// Numeric output is stable across launches, while instance IDs stay fresh.
    func suggestedStack(for seed: FractalPrimitiveKind, size: Float,
                        secondarySize: Float? = nil,
                        variation: UInt64, eligibleKinds: Set<SpaceWarpKind>,
                        operationBudget: Int = WarpCatalog.suggestedOperationBudget) -> [SpaceWarpOpValue]? {
        guard seed != .mandelboxSeed, compatibleSeeds.contains(seed),
              size.isFinite, recommendedSizeRange.contains(size),
              Self.acceptsSecondaryDimension(secondarySize, for: seed),
              let authored = instantiate(ifAllowed: eligibleKinds.contains),
              !authored.isEmpty, authored.count <= Int(kMaxSpaceWarpOps),
              Self.operationCount(authored) <= min(operationBudget, Int(kMaxSpaceWarpOps))
        else { return nil }
        var ops = authored
        if variation > 0 {
            var random = WarpRecipeVariation(seed: variation, recipeID: id.rawValue)
            for parameter in parameterRanges {
                guard ops.indices.contains(parameter.operationIndex) else { return nil }
                let kind = ops[parameter.operationIndex].kind
                let allowed = kind.range(for: parameter.field)
                let lower = max(allowed.lowerBound, parameter.range.lowerBound)
                let upper = min(allowed.upperBound, parameter.range.upperBound)
                guard lower.isFinite, upper.isFinite, lower <= upper else { return nil }
                let value = lower + (upper - lower) * random.nextUnitFloat()
                ops[parameter.operationIndex][parameter.field] = value
            }
        }
        return ops
    }

    private static func acceptsSecondaryDimension(_ value: Float?, for seed: FractalPrimitiveKind) -> Bool {
        let size = value ?? FormulaCatalog.getParam(seed.bundledFormulaParams, index: 2)
        guard size.isFinite else { return false }
        // Thick tubes can fill an entire repeated cell. Keep suggestions inside
        // a useful envelope, without clamping or changing the user's dimensions.
        switch seed {
        case .torus, .capsule: return (0.05...0.6).contains(size)
        case .cylinder, .cone, .hexagonalPrism: return (0.1...1.0).contains(size)
        case .pyramid: return (0.25...1.2).contains(size)
        default: return true
        }
    }

    static func operationCount(_ ops: [SpaceWarpOpValue]) -> Int {
        // Each member of a group executes once per pass. Sum per-member work
        // instead of treating a repeated group as one cheap authored slot.
        ops.reduce(0) { $0 + ($1.groupID == nil ? 1 : $1.effectiveGroupIterations) }
    }
}

struct WarpRecipeParameterRange: Sendable {
    let operationIndex: Int
    let field: SpaceWarpField
    let range: ClosedRange<Float>
}

private struct WarpRecipeVariation {
    private var state: UInt64

    init(seed: UInt64, recipeID: String) {
        // Fixed FNV-1a seed; Swift's Hasher is intentionally process-randomized.
        state = recipeID.utf8.reduce(UInt64(14695981039346656037)) {
            ($0 ^ UInt64($1)) &* 1099511628211
        } ^ seed
    }

    mutating func nextUnitFloat() -> Float {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Float(state >> 40) / Float(1 << 24)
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

/// Build one recipe op from its kind defaults, overriding only the fields a recipe
/// cares about. Each call mints a fresh UUID so a recipe can be applied repeatedly
/// without ForEach id collisions.
func warpOp(_ kind: SpaceWarpKind, strength: Float? = nil,
            p1: Float? = nil, p2: Float? = nil, axis: SIMD3<Float>? = nil) -> SpaceWarpOpValue {
    var op = SpaceWarpOpValue(kind: kind)
    if let strength { op.strength = strength }
    if let p1 { op.p1 = p1 }
    if let p2 { op.p2 = p2 }
    if let axis { op.axis = axis }
    return op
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
    var isEnabled: Bool
    /// Contiguous ops sharing an id execute as one repeat group. Optional fields
    /// make pre-group scene files decode as the original flat, one-pass stack.
    var groupID: UUID?
    var groupIterations: Int?
    var groupMode: SpaceWarpGroupMode?
    /// Display name of a saved group instance. Never packed into Metal.
    var groupName: String?

    var kind: SpaceWarpKind { SpaceWarpKind(rawValue: type) ?? .twist }

    // These controls occupy a formerly unused GPU slot. Their named scene
    // keys distinguish an authored value from arbitrary p2 data in older files.
    private enum CodingKeys: String, CodingKey {
        case id, type, strength, p1, isEnabled, groupID, groupIterations, groupMode, groupName
        case scalar2 = "p2"
        case storedAxis = "axis"
        case reverseTwist, ripplePhaseDegrees, kaleidoscopeRotationDegrees, shellOffset
        case control2
        case controlAxis
    }

    /// Kinds whose axis sliders (or Source Angle, in `axis.z`) were added after
    /// scenes of that kind already existed. Those scenes carry an `axis` the
    /// transform never read, so the authored value lives under `controlAxis`
    /// and a scene without it gets the kind's default, rendering as it always
    /// did. `axis` in the file is left as it was for older builds to read.
    private static func axisIsLateControl(_ type: Int32) -> Bool {
        switch SpaceWarpKind(rawValue: type) {
        case .kaleidoscope, .circle, .inversion, .tiling, .icosahedralCut,
             .mirror, .boxFold, .mandelboxStep, .compressionShells: return true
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
            case .axisX: axis.x = newValue
            case .axisY: axis.y = newValue
            case .axisZ: axis.z = newValue
            }
        }
    }

    init(id: UUID = UUID(), type: Int32, strength: Float, p1: Float, p2: Float,
         axis: SIMD3<Float>, isEnabled: Bool, groupID: UUID? = nil,
         groupIterations: Int? = nil, groupMode: SpaceWarpGroupMode? = nil) {
        self.id = id; self.type = type; self.strength = strength
        self.p1 = p1; self.storedAxis = axis; self.isEnabled = isEnabled
        self.groupID = groupID; self.groupIterations = groupIterations
        self.groupMode = groupMode
        self.p2 = p2
    }

    var effectiveGroupIterations: Int {
        min(max(groupIterations ?? 1, 1), Int(kMaxSpaceWarpGroupIterations))
    }

    var effectiveGroupMode: SpaceWarpGroupMode {
        groupMode ?? .repeatOutput
    }

    /// Add a music offset to one field, clamped to that field's range for this kind.
    /// Used by the snapshot fold so audio modulation stays inside valid bounds.
    mutating func applyAudioDelta(_ delta: Float, field: SpaceWarpField) {
        let r = kind.range(for: field)
        self[field] = min(r.upperBound, max(r.lowerBound, self[field] + delta))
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
        for var op in self {
            if op.groupID != currentRun {
                // Run boundary: the group that just ended can never legally continue.
                if let finished = currentRun { closedGroups.insert(finished) }
                currentRun = op.groupID
                // Per-FRAGMENT replacement (not a per-groupID map): [G, x, G, y, G]
                // must yield THREE distinct groups, or the heal re-splits itself.
                replacementID = nil
                if let groupID = op.groupID, closedGroups.contains(groupID) {
                    replacementID = UUID()
                }
            }
            if let replacementID { op.groupID = replacementID }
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

    init(_ op: SpaceWarpOpValue) {
        type = op.type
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
    if kind == .kaleidoscope && n.y < -0.9999 {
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
    case .vortex:
        p1 = max(v.p1, 0.05)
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
    case .parallelepiped:
        // Upper-triangle entries of S⁻¹; a Cell Size near zero switches the repeat off.
        let shear = LinearWarpMatrix.parallelepipedInverseShear(v.axis)
        return SpaceWarpOp(type: v.type, strength: 0, p1: v.p1 < 0.05 ? 0 : v.p1, p2: 0,
                           axisX: shear.x, axisY: shear.y, axisZ: shear.z, groupControl: 0)
    case .rgbMatrix:
        // p1/p2 = s·cos h, s·sin h; the axis fields are the per-channel gains.
        let chroma = LinearWarpMatrix.rgbChroma(hueDegrees: v.p1, saturation: v.p2)
        let gains = LinearWarpMatrix.rgbGains(v.axis)
        return SpaceWarpOp(type: v.type, strength: 0, p1: chroma.x, p2: chroma.y,
                           axisX: gains.x, axisY: gains.y, axisZ: gains.z, groupControl: 0)
    case .tensor:
        // The full-amount tensor. The packer blends it with Amount, which
        // then occupies all six operands (see `blendedTensorOp`).
        let m = LinearWarpMatrix.tensor(turnDegrees: v.p1, tiltDegrees: v.p2, stretches: v.axis)
        return SpaceWarpOp(type: v.type, strength: m[1][0], p1: m[2][0], p2: m[2][1],
                           axisX: m[0][0], axisY: m[1][1], axisZ: m[2][2], groupControl: 0)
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
    let cap = Int(kMaxSpaceWarpOps)
    guard ops.count > cap else { return ops }
    var index = 0
    while index < cap {
        if let groupID = ops[index].groupID {
            var end = index
            while end < ops.count, ops[end].groupID == groupID { end += 1 }
            if end > cap { break }   // whole group doesn't fit → stop before it
            index = end
        } else {
            index += 1
        }
    }
    let fit = min(index, cap)
    print("⚠️ Space-warp stack exceeds GPU capacity (\(ops.count) ops > \(cap)); dropped \(ops.count - fit) trailing op(s), keeping repeat groups intact.")
    return Array(ops.prefix(fit))
}

/// Bit set by `spaceWarpTypeMask` when any enabled op belongs to a repeat group
/// (`kWarpTypeMaskGroupBit` in ShaderConfig.h).
/// Bit 31 (the sign bit), so raw values 0…30 are all available to kinds.
let kSpaceWarpTypeMaskGroupBit: Int32 = 31

/// FC_WARP_TYPE_MASK for an AUTHORED stack: bit `type` for every enabled op of a
/// known type, plus the group bit when any enabled op is grouped.
/// Deliberately a function of type / enabled / grouping only — never of slider
/// or audio-driven values — so live edits and music modulation cannot change the
/// pipeline key. The packer only drops or fuses ops, so every packed stack is
/// covered by its authored mask (asserted in `cSpaceWarpStack`).
func spaceWarpTypeMask(_ ops: [SpaceWarpOpValue]) -> Int32 {
    var mask: Int32 = 0
    for op in ops where op.isEnabled {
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
                if base[index].groupControl != 0 { mask |= 1 << kSpaceWarpTypeMaskGroupBit }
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

    mutating func pack(_ ops: [SpaceWarpOpValue]) -> SpaceWarpStack {
        let maxN = Int(kMaxSpaceWarpOps)
        packedSlotMap = PackedWarpSlots()
        var stack = SpaceWarpStack()
        SpaceWarpStackSimplifier.collectIndices(in: ops, enabledOnly: true, into: &retained)
        if retained.count > maxN {
            let fitting = spaceWarpOpsFittingGPUCap(retained.map { ops[$0] })
            retained.removeLast(retained.count - fitting.count)
        }
        guard !retained.isEmpty else { return stack }
        if bakedSlots.isEmpty {
            bakedSlots = Array(repeating: nil, count: maxN)
        }

        withUnsafeMutablePointer(to: &stack.ops) { tuple in
            tuple.withMemoryRebound(to: SpaceWarpOp.self, capacity: maxN) { base in
                var groupStart = 0
                var previousGroup: UUID?
                for (i, source) in retained.enumerated() {
                    let value = ops[source]
                    if source < maxN { packedSlotMap.record(value.kind, source: source, packed: i) }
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
                    let full = base[i]
                    base[i].strength = value.strength
                    switch value.type {
                    case SpaceWarpKind.tensor.rawValue:
                        base[i] = blendedTensorOp(full, amount: value.strength)
                    case SpaceWarpKind.coxeter.rawValue, SpaceWarpKind.icosahedralCut.rawValue:
                        base[i].axisZ = value.axis.z
                    case SpaceWarpKind.rotate.rawValue:
                        let angle = value.strength * (.pi / 180)
                        base[i].p1 = cosf(angle)
                        base[i].p2 = sinf(angle)
                    default:
                        break
                    }
                    if let id = value.groupID {
                        if id == previousGroup {
                            base[groupStart].groupControl += 1
                        } else {
                            groupStart = i
                            let feedback = value.effectiveGroupMode == .mandelboxRecurrence
                                ? Int(kSpaceWarpGroupMandelboxFeedback) : 0
                            let passes = value.effectiveGroupIterations << Int(kSpaceWarpGroupIterationShift)
                            base[i].groupControl = Int32(feedback | passes | 1)
                        }
                    }
                    previousGroup = value.groupID
                }
            }
        }
        stack.count = Int32(retained.count)
        assert(spaceWarpTypeMask(packed: stack) & ~spaceWarpTypeMask(ops) == 0,
               "packed space-warp stack uses an op type or group missing from the authored FC_WARP_TYPE_MASK")
        return stack
    }
}

/// GPU Tensor operands: `(1 − t)·I + t·M` for Amount t, from the full-amount
/// tensor M baked by `precomputedGPUOp` (xy in `strength`, xz/yz in p1/p2,
/// the diagonal in the axis fields). The symmetric result needs all six
/// floats, so the shader reads `strength` as the xy entry, not as Amount.
private func blendedTensorOp(_ full: SpaceWarpOp, amount: Float) -> SpaceWarpOp {
    let t = min(max(amount, 0), 1)
    var op = full
    op.strength = t * full.strength
    op.p1 = t * full.p1
    op.p2 = t * full.p2
    op.axisX = 1 - t + t * full.axisX
    op.axisY = 1 - t + t * full.axisY
    op.axisZ = 1 - t + t * full.axisZ
    return op
}

/// Shared CPU math of the three linear-map transforms (Parallelepiped, RGB
/// Matrix, Tensor). The packer uses it to build GPU operands and the guide
/// diagram uses `matrix(for:)` to draw the same map.
enum LinearWarpMatrix {
    static let maxSkewDegrees: Float = 75
    /// Unit grey diagonal (1, 1, 1)/√3 — the hue axis of the RGB matrix.
    static let greyAxis = SIMD3<Float>(repeating: 1 / Float(3).squareRoot())

    /// `(S⁻¹)ₓᵧ, (S⁻¹)ₓ_z, (S⁻¹)ᵧ_z` for the shear S whose Y edge leans toward X by
    /// Skew XY and whose Z edge leans toward X and Y by Skew XZ and Skew YZ.
    static func parallelepipedInverseShear(_ skewDegrees: SIMD3<Float>) -> SIMD3<Float> {
        let limited = simd_clamp(skewDegrees, SIMD3(repeating: -maxSkewDegrees), SIMD3(repeating: maxSkewDegrees))
        let t = SIMD3<Float>(tanf(limited.x * .pi / 180), tanf(limited.y * .pi / 180), tanf(limited.z * .pi / 180))
        return SIMD3<Float>(-t.x, t.x * t.z - t.y, -t.z)
    }

    /// `(s·cos h, s·sin h)`: how the chroma plane (across the grey diagonal) turns and scales.
    static func rgbChroma(hueDegrees: Float, saturation: Float) -> SIMD2<Float> {
        let s = max(saturation, 0)
        let h = hueDegrees * .pi / 180
        return SIMD2<Float>(s * cosf(h), s * sinf(h))
    }

    static func rgbGains(_ gains: SIMD3<Float>) -> SIMD3<Float> {
        simd_max(gains, SIMD3<Float>(repeating: 0.05))
    }

    /// `R Λ Rᵀ` with R = turn about Y · tilt about X and Λ the principal stretches.
    static func tensor(turnDegrees: Float, tiltDegrees: Float, stretches: SIMD3<Float>) -> simd_float3x3 {
        let yaw = turnDegrees * .pi / 180, pitch = tiltDegrees * .pi / 180
        let turn = simd_float3x3(simd_quatf(angle: yaw, axis: SIMD3<Float>(0, 1, 0)))
        let tilt = simd_float3x3(simd_quatf(angle: pitch, axis: SIMD3<Float>(1, 0, 0)))
        let frame = turn * tilt
        let lambda = simd_float3x3(diagonal: simd_max(stretches, SIMD3<Float>(repeating: 0.05)))
        return frame * lambda * frame.transpose
    }

    /// The full-amount matrix of a linear-map op, or nil for any other kind.
    /// (Parallelepiped's optional cell repeat is not part of the matrix.)
    static func matrix(for op: SpaceWarpOpValue) -> simd_float3x3? {
        switch op.kind {
        case .parallelepiped:
            let k = parallelepipedInverseShear(op.axis)
            return simd_float3x3(rows: [SIMD3<Float>(1, k.x, k.y), SIMD3<Float>(0, 1, k.z), SIMD3<Float>(0, 0, 1)])
        case .rgbMatrix:
            let chroma = rgbChroma(hueDegrees: op.p1, saturation: op.p2)
            let n = greyAxis
            let grey = simd_float3x3(columns: (n * n.x, n * n.y, n * n.z))   // n nᵀ
            let across = matrix_identity_float3x3 - grey
            let cross = simd_float3x3(rows: [SIMD3<Float>(0, -n.z, n.y), SIMD3<Float>(n.z, 0, -n.x), SIMD3<Float>(-n.y, n.x, 0)])
            let mix = grey + chroma.x * across + chroma.y * cross
            return simd_float3x3(diagonal: rgbGains(op.axis)) * mix
        case .tensor:
            return tensor(turnDegrees: op.p1, tiltDegrees: op.p2, stretches: op.axis)
        default:
            return nil
        }
    }
}

/// One-shot packing for callers without a persistent render-settings cache.
func cSpaceWarpStack(from ops: [SpaceWarpOpValue]) -> SpaceWarpStack {
    var packer = SpaceWarpStackPacker()
    return packer.pack(ops)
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
