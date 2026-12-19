//
//  GradientColorSystem.swift
//  Threshold
//
//  Replaces hardcoded palettes with a user-editable gradient system.
//  Inspired by GMT-fractals' dual-layer gradient with multiple mapping modes.
//
//  Each gradient has up to 8 color stops at arbitrary positions (0-1).
//  The gradient is sampled using different mapping modes (orbit trap, iteration,
//  depth, angle, normal) to produce the final fractal color.
//

import Foundation
import simd

/// `ColorScheme` used to be a separate enum. Keep the old API surface mapped to
/// the new gradient preset system so older preset/scene code continues to compile.
typealias ColorScheme = GradientPreset

// MARK: - Gradient Stop

/// A single color stop in a gradient, with position and color.
struct GradientStop: Codable, Identifiable, Equatable {
    let id: UUID
    var position: Float   // 0.0 - 1.0, where it sits in the gradient
    var color: SIMD3<Float>  // RGB, 0-1 range
    
    init(position: Float, color: SIMD3<Float>) {
        self.id = UUID()
        self.position = simd_clamp(position, 0, 1)
        self.color = color
    }
    
    init(position: Float, r: Float, g: Float, b: Float) {
        self.init(position: position, color: SIMD3<Float>(r, g, b))
    }
}

// MARK: - Color Mapping Mode

/// How the gradient is sampled from the fractal's orbit data.
/// Each mode produces a different visual interpretation of the fractal geometry.
enum ColorMappingMode: Int, Codable, CaseIterable {
    case orbitTrap    = 0  // Distance to orbit trap (default, classic look)
    case iterations   = 1  // Normalized iteration count
    case zDepth       = 2  // Distance from camera (depth-based)
    case angle        = 3  // Angle of trap position (polar coloring)
    case normal       = 4  // Surface normal direction
    case blended      = 5  // Mix of orbit trap + iteration (smooth blending)
    
    var displayName: String {
        switch self {
        case .orbitTrap:  return String(localized: "Orbit Trap")
        case .iterations: return String(localized: "Iterations")
        case .zDepth:     return String(localized: "Z-Depth")
        case .angle:      return String(localized: "Angle")
        case .normal:     return String(localized: "Normal")
        case .blended:    return String(localized: "Blended")
        }
    }
}

// MARK: - Gradient Color Map

/// A complete gradient definition: sorted color stops + mapping mode.
struct GradientColorMap: Codable, Identifiable, Equatable {
    let id: UUID
    var name: String
    var stops: [GradientStop]
    var mappingMode: ColorMappingMode
    var repeatCount: Float    // How many times the gradient repeats (1.0 = once)
    var offset: Float         // Shifts the gradient start point (0-1)
    var smoothing: Float      // 0 = linear interpolation, 1 = smoothstep easing (default 1.0)
    
    init(name: String, stops: [GradientStop], mappingMode: ColorMappingMode = .blended,
         repeatCount: Float = 1.0, offset: Float = 0.0, smoothing: Float = 1.0) {
        self.id = UUID()
        self.name = name
        self.stops = stops.sorted { $0.position < $1.position }
        self.mappingMode = mappingMode
        self.repeatCount = repeatCount
        self.offset = offset
        self.smoothing = smoothing
    }
    
    /// Sort stops by position
    mutating func sortStops() {
        stops.sort { $0.position < $1.position }
    }
    
    /// Evaluate gradient at position t (0-1), applying repeat and offset
    func evaluate(at t: Float) -> SIMD3<Float> {
        guard !stops.isEmpty else { return SIMD3<Float>(1, 1, 1) }
        guard stops.count > 1 else { return stops[0].color }
        
        // Apply repeat and offset
        let mapped = fract(t * repeatCount + offset)
        
        // Find surrounding stops
        var lower = stops[0]
        var upper = stops[stops.count - 1]
        
        for i in 0..<(stops.count - 1) {
            if mapped >= stops[i].position && mapped <= stops[i + 1].position {
                lower = stops[i]
                upper = stops[i + 1]
                break
            }
        }
        
        // Interpolate
        let range = upper.position - lower.position
        guard range > 0 else { return lower.color }
        let localT = (mapped - lower.position) / range
        
        // Apply smoothstep for smoother transitions
        let smoothT = smoothing > 0 ? smoothstep(localT) * smoothing + localT * (1 - smoothing) : localT
        
        return simd_mix(lower.color, upper.color, SIMD3<Float>(repeating: smoothT))
    }
    
    /// Convert to shader-compatible stop arrays (colors + positions, padded to MAX_GRADIENT_STOPS)
    func toShaderStops() -> (colors: [SIMD4<Float>], count: Int) {
        let maxStops = 8
        var colors: [SIMD4<Float>] = Array(repeating: SIMD4<Float>(0, 0, 0, 0), count: maxStops)
        
        let sorted = stops.sorted { $0.position < $1.position }
        let count = min(sorted.count, maxStops)
        
        for i in 0..<count {
            // Pack color (xyz) + position (w) into a single float4
            colors[i] = SIMD4<Float>(sorted[i].color.x, sorted[i].color.y, sorted[i].color.z, sorted[i].position)
        }
        
        return (colors, count)
    }
    
    private func fract(_ x: Float) -> Float {
        return x - floor(x)
    }
    
    private func smoothstep(_ x: Float) -> Float {
        let t = simd_clamp(x, 0, 1)
        return t * t * (3 - 2 * t)
    }
}

// MARK: - Gradient Presets

/// Factory for built-in gradient presets that replace the old hardcoded ColorScheme palettes.
/// Users can start from these and customize, or create from scratch.
enum GradientPreset: String, CaseIterable, Codable {
    case classic
    case ocean
    case fire
    case forest
    case nebula
    case mono
    case aurora
    case volcanic
    case neonCyber
    case neonSunset
    case neonMatrix
    case rainbow
    case infrared
    case twilight
    
    var displayName: String {
        switch self {
        case .classic:    return String(localized: "Classic")
        case .ocean:      return String(localized: "Ocean")
        case .fire:       return String(localized: "Fire")
        case .forest:     return String(localized: "Forest")
        case .nebula:     return String(localized: "Nebula")
        case .mono:       return String(localized: "Mono")
        case .aurora:     return String(localized: "Aurora")
        case .volcanic:   return String(localized: "Volcanic")
        case .neonCyber:  return String(localized: "Neon Cyber")
        case .neonSunset: return String(localized: "Neon Sunset")
        case .neonMatrix: return String(localized: "Neon Matrix")
        case .rainbow:    return String(localized: "Rainbow")
        case .infrared:   return String(localized: "Infrared")
        case .twilight:   return String(localized: "Twilight")
        }
    }
    
    var icon: String {
        switch self {
        case .classic:    return "paintpalette"
        case .ocean:      return "water.waves"
        case .fire:       return "flame"
        case .forest:     return "leaf"
        case .nebula:     return "sparkles"
        case .mono:       return "circle.lefthalf.filled"
        case .aurora:     return "rainbow"
        case .volcanic:   return "mountain.2"
        case .neonCyber:  return "bolt.circle.fill"
        case .neonSunset: return "sun.horizon.fill"
        case .neonMatrix: return "chevron.left.forwardslash.chevron.right"
        case .rainbow:    return "rainbow"
        case .infrared:   return "thermometer.high"
        case .twilight:   return "moon.stars"
        }
    }

    /// Whether this preset should enable neon mode in the shader
    var isNeonMode: Bool {
        switch self {
        case .neonCyber, .neonSunset, .neonMatrix: return true
        default: return false
        }
    }
    
    /// Suggested post-processing for this preset
    /// Grading a preset applies when picked. Gamma is an exponent on the
    /// final linear colour (below 1 brightens), and the drawable is linear, so
    /// the display encodes again on top of it. The original values (0.35 to
    /// 0.5) lifted the shadows twice and left every preset washed out; these
    /// sit near the new-scene default of 0.85 and keep each preset's relative
    /// character. Contrast pivots on 0.5, so it is raised only modestly: more
    /// would clip the shadows to black.
    var postProcessing: (saturation: Float, contrast: Float, gamma: Float) {
        switch self {
        case .classic:    return (2.2, ControlCatalog.colorSchemeContrast.defaultValue, 0.85)
        case .ocean:      return (1.8, 1.25, 0.80)
        case .fire:       return (2.2, 1.30, 0.78)
        case .forest:     return (1.8, 1.25, 0.82)
        case .nebula:     return (2.3, 1.28, 0.78)
        case .mono:       return (0.6, 1.40, 0.82)
        case .aurora:     return (2.5, 1.28, 0.76)
        case .volcanic:   return (2.0, 1.42, 0.74)
        case .neonCyber:  return (2.8, 1.30, 0.74)
        case .neonSunset: return (2.6, 1.32, 0.76)
        case .neonMatrix: return (3.0, 1.45, 0.72)
        case .rainbow:    return (2.0, 1.25, 0.80)
        case .infrared:   return (1.5, 1.38, 0.76)
        case .twilight:   return (1.8, 1.28, 0.80)
        }
    }
    
    /// Neon mode parameters for neon presets
    var neonParams: (hueFreq: Float, hueOffset: Float, bandFreq: Float, stripeFreq: Float,
                     stripeStrength: Float, glowSharpness: Float, satPower: Float) {
        switch self {
        case .neonCyber:  return (1.5, 0.0, 3.0, 0.0, 0.0, 4.0, 0.2)
        case .neonSunset: return (2.0, 0.33, 0.0, 0.0, 0.0, 2.5, 0.25)
        case .neonMatrix: return (0.5, 0.0, 6.0, 0.0, 0.0, 5.0, 0.15)
        default:          return (1.5, 0.0, 2.0, 0.0, 0.0, 3.0, 0.3)
        }
    }

    /// Create the gradient color map for this preset
    func makeGradient() -> GradientColorMap {
        switch self {
        case .classic:
            return GradientColorMap(name: "Classic", stops: [
                GradientStop(position: 0.0,  r: 0.05, g: 0.02, b: 0.02),
                GradientStop(position: 0.25, r: 1.0,  g: 0.1,  b: 0.1),
                GradientStop(position: 0.5,  r: 0.2,  g: 0.4,  b: 0.9),
                GradientStop(position: 0.75, r: 1.0,  g: 0.8,  b: 0.0),
                GradientStop(position: 1.0,  r: 0.0,  g: 0.2,  b: 0.8),
            ])
        case .ocean:
            return GradientColorMap(name: "Ocean", stops: [
                GradientStop(position: 0.0,  r: 0.0,  g: 0.05, b: 0.15),
                GradientStop(position: 0.3,  r: 0.0,  g: 0.3,  b: 1.0),
                GradientStop(position: 0.6,  r: 0.0,  g: 0.9,  b: 0.8),
                GradientStop(position: 1.0,  r: 0.4,  g: 1.0,  b: 1.0),
            ])
        case .fire:
            return GradientColorMap(name: "Fire", stops: [
                GradientStop(position: 0.0,  r: 0.1,  g: 0.0,  b: 0.0),
                GradientStop(position: 0.25, r: 0.8,  g: 0.1,  b: 0.0),
                GradientStop(position: 0.5,  r: 1.0,  g: 0.4,  b: 0.0),
                GradientStop(position: 0.75, r: 1.0,  g: 0.8,  b: 0.1),
                GradientStop(position: 1.0,  r: 1.0,  g: 1.0,  b: 0.5),
            ])
        case .forest:
            return GradientColorMap(name: "Forest", stops: [
                GradientStop(position: 0.0,  r: 0.05, g: 0.1,  b: 0.02),
                GradientStop(position: 0.3,  r: 0.1,  g: 0.8,  b: 0.2),
                GradientStop(position: 0.6,  r: 0.6,  g: 0.4,  b: 0.1),
                GradientStop(position: 1.0,  r: 0.8,  g: 1.0,  b: 0.2),
            ])
        case .nebula:
            return GradientColorMap(name: "Nebula", stops: [
                GradientStop(position: 0.0,  r: 0.05, g: 0.0,  b: 0.1),
                GradientStop(position: 0.25, r: 0.6,  g: 0.0,  b: 1.0),
                GradientStop(position: 0.5,  r: 1.0,  g: 0.2,  b: 0.6),
                GradientStop(position: 0.75, r: 0.2,  g: 0.6,  b: 1.0),
                GradientStop(position: 1.0,  r: 0.8,  g: 0.1,  b: 0.9),
            ])
        case .mono:
            return GradientColorMap(name: "Mono", stops: [
                GradientStop(position: 0.0,  r: 0.02, g: 0.02, b: 0.03),
                GradientStop(position: 0.5,  r: 0.5,  g: 0.5,  b: 0.55),
                GradientStop(position: 1.0,  r: 1.0,  g: 1.0,  b: 0.95),
            ])
        case .aurora:
            return GradientColorMap(name: "Aurora", stops: [
                GradientStop(position: 0.0,  r: 0.0,  g: 0.1,  b: 0.05),
                GradientStop(position: 0.25, r: 0.0,  g: 1.0,  b: 0.4),
                GradientStop(position: 0.5,  r: 0.0,  g: 0.6,  b: 1.0),
                GradientStop(position: 0.75, r: 0.8,  g: 0.2,  b: 1.0),
                GradientStop(position: 1.0,  r: 0.0,  g: 0.9,  b: 0.7),
            ])
        case .volcanic:
            return GradientColorMap(name: "Volcanic", stops: [
                GradientStop(position: 0.0,  r: 0.02, g: 0.01, b: 0.01),
                GradientStop(position: 0.3,  r: 0.05, g: 0.02, b: 0.02),
                GradientStop(position: 0.6,  r: 1.0,  g: 0.3,  b: 0.0),
                GradientStop(position: 0.85, r: 1.0,  g: 0.8,  b: 0.1),
                GradientStop(position: 1.0,  r: 0.8,  g: 0.1,  b: 0.0),
            ])
        case .neonCyber:
            return GradientColorMap(name: "Neon Cyber", stops: [
                GradientStop(position: 0.0,  r: 0.1,  g: 0.0,  b: 0.15),
                GradientStop(position: 0.33, r: 1.0,  g: 0.0,  b: 0.6),
                GradientStop(position: 0.66, r: 0.0,  g: 1.0,  b: 1.0),
                GradientStop(position: 1.0,  r: 0.6,  g: 0.0,  b: 1.0),
            ])
        case .neonSunset:
            return GradientColorMap(name: "Neon Sunset", stops: [
                GradientStop(position: 0.0,  r: 0.15, g: 0.0,  b: 0.1),
                GradientStop(position: 0.33, r: 1.0,  g: 0.4,  b: 0.0),
                GradientStop(position: 0.66, r: 1.0,  g: 0.0,  b: 0.5),
                GradientStop(position: 1.0,  r: 0.5,  g: 0.0,  b: 1.0),
            ])
        case .neonMatrix:
            return GradientColorMap(name: "Neon Matrix", stops: [
                GradientStop(position: 0.0,  r: 0.0,  g: 0.05, b: 0.0),
                GradientStop(position: 0.33, r: 0.0,  g: 1.0,  b: 0.0),
                GradientStop(position: 0.66, r: 0.0,  g: 0.6,  b: 0.2),
                GradientStop(position: 1.0,  r: 0.5,  g: 1.0,  b: 0.5),
            ])
        case .rainbow:
            return GradientColorMap(name: "Rainbow", stops: [
                GradientStop(position: 0.0,   r: 1.0, g: 0.0, b: 0.0),
                GradientStop(position: 0.167, r: 1.0, g: 0.5, b: 0.0),
                GradientStop(position: 0.333, r: 1.0, g: 1.0, b: 0.0),
                GradientStop(position: 0.5,   r: 0.0, g: 1.0, b: 0.0),
                GradientStop(position: 0.667, r: 0.0, g: 0.5, b: 1.0),
                GradientStop(position: 0.833, r: 0.5, g: 0.0, b: 1.0),
                GradientStop(position: 1.0,   r: 1.0, g: 0.0, b: 0.5),
            ])
        case .infrared:
            return GradientColorMap(name: "Infrared", stops: [
                GradientStop(position: 0.0,  r: 0.0,  g: 0.0,  b: 0.0),
                GradientStop(position: 0.25, r: 0.2,  g: 0.0,  b: 0.5),
                GradientStop(position: 0.5,  r: 1.0,  g: 0.0,  b: 0.0),
                GradientStop(position: 0.75, r: 1.0,  g: 0.8,  b: 0.0),
                GradientStop(position: 1.0,  r: 1.0,  g: 1.0,  b: 1.0),
            ])
        case .twilight:
            return GradientColorMap(name: "Twilight", stops: [
                GradientStop(position: 0.0,  r: 0.0,  g: 0.0,  b: 0.1),
                GradientStop(position: 0.3,  r: 0.2,  g: 0.1,  b: 0.5),
                GradientStop(position: 0.5,  r: 0.8,  g: 0.3,  b: 0.4),
                GradientStop(position: 0.7,  r: 1.0,  g: 0.6,  b: 0.2),
                GradientStop(position: 1.0,  r: 1.0,  g: 0.9,  b: 0.5),
            ])
        }
    }
}

// MARK: - Gradient Manager

/// Manages the active gradient and provides shader-ready data.
/// Owned by RenderSettings for thread-safe access.
struct GradientState: Codable, Equatable {
    var gradient: GradientColorMap
    var gradientPreset: GradientPreset?  // Which preset this came from (nil if custom)
    
    // Backward-compatible decoding: old archives may contain useGradientColoring (always true, now removed).
    private enum CodingKeys: String, CodingKey {
        case gradient, gradientPreset, useGradientColoring
    }
    
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.gradient = try c.decode(GradientColorMap.self, forKey: .gradient)
        self.gradientPreset = try c.decodeIfPresent(GradientPreset.self, forKey: .gradientPreset)
        _ = try c.decodeIfPresent(Bool.self, forKey: .useGradientColoring) // discard legacy field
    }
    
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(gradient, forKey: .gradient)
        try c.encodeIfPresent(gradientPreset, forKey: .gradientPreset)
    }
    
    init() {
        self.gradient = GradientPreset.classic.makeGradient()
        self.gradientPreset = .classic
    }
    
    init(preset: GradientPreset) {
        self.gradient = preset.makeGradient()
        self.gradientPreset = preset
    }
    
    /// Apply a preset, replacing the gradient stops/name but preserving
    /// user-chosen mapping settings (mappingMode, repeatCount, offset, smoothing).
    mutating func applyPreset(_ preset: GradientPreset) {
        applyPalette(GradientState(preset: preset))
    }

    /// Keep the source palette's identity, including custom stop IDs.
    mutating func applyPalette(_ source: GradientState) {
        var replacement = source.gradient
        replacement.mappingMode = gradient.mappingMode
        replacement.repeatCount = gradient.repeatCount
        replacement.offset = gradient.offset
        replacement.smoothing = gradient.smoothing
        gradient = replacement
        gradientPreset = source.gradientPreset
    }
    
    /// Mark as custom (when user edits stops)
    mutating func markAsCustom() {
        gradientPreset = nil
    }
}

// MARK: - Classic look palettes

extension GradientPreset {
    /// The Feb 2026 build's fixed 3-colour palettes (git tag archive/After-Sphere,
    /// ColorScheme.palette), used by the Classic look: color1, color2, color3 and
    /// the alt mix factors. Presets added later reuse Nebula, the era default.
    var classicPalette: (color1: SIMD3<Float>, color2: SIMD3<Float>, color3: SIMD3<Float>, altMix: SIMD3<Float>) {
        switch self {
        case .classic:    return ([1.0, 0.1, 0.1], [0.2, 0.4, 0.9], [1.0, 0.8, 0.0], [1.0, 1.0, 0.5])
        case .ocean:      return ([0.0, 0.3, 1.0], [0.0, 0.9, 0.8], [0.4, 1.0, 1.0], [0.6, 1.0, 0.3])
        case .fire:       return ([1.0, 0.2, 0.0], [1.0, 0.6, 0.0], [1.0, 1.0, 0.2], [1.0, 0.8, 0.5])
        case .forest:     return ([0.1, 0.8, 0.2], [0.6, 0.4, 0.1], [0.8, 1.0, 0.2], [0.8, 0.9, 0.4])
        case .mono:       return ([0.1, 0.1, 0.15], [0.5, 0.5, 0.55], [1.0, 1.0, 0.95], [1.0, 1.0, 0.2])
        case .aurora:     return ([0.0, 1.0, 0.4], [0.0, 0.6, 1.0], [0.8, 0.2, 1.0], [0.9, 1.2, 0.6])
        case .volcanic:   return ([0.05, 0.02, 0.02], [1.0, 0.3, 0.0], [1.0, 0.8, 0.1], [1.5, 0.7, 0.4])
        case .neonCyber:  return ([1.0, 0.0, 0.6], [0.0, 1.0, 1.0], [0.6, 0.0, 1.0], [1.0, 1.0, 0.8])
        case .neonSunset: return ([1.0, 0.4, 0.0], [1.0, 0.0, 0.5], [0.5, 0.0, 1.0], [1.2, 0.9, 0.7])
        case .neonMatrix: return ([0.0, 1.0, 0.0], [0.0, 0.6, 0.2], [0.5, 1.0, 0.5], [0.8, 1.0, 0.6])
        case .nebula, .rainbow, .infrared, .twilight:
            return ([0.6, 0.0, 1.0], [1.0, 0.2, 0.6], [0.2, 0.6, 1.0], [1.0, 1.0, 0.5])
        }
    }
}
