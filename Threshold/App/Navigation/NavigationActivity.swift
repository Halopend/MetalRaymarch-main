import SwiftUI

extension ControlStateStore {
    /// Enabled scene effects, independent of the currently selected page.
    func showsActivityDot(for target: AppNavigationTarget?) -> Bool {
        switch target {
        case .workspace(.shape), .route(.shape(.primitives)):
            return hasActivePrimitives
        case .route(.shape(.transformations)):
            _ = spaceWarpStructureRevision
            return spaceWarpStack.contains { $0.isEffectivelyEnabled } || isSphericalInversionActive
        case .route(.shape(.space)):
            return safetyBubble.enabled
        case .route(.shape(.bounding)):
            return quality.boundingSphereSkipEnabled || quality.boundToSpaceEnabled
        case .route(.look(.lighting)):
            return color.cellShadingEnabled || color.vignetteStrength > 0
                || color.tonemapStrength > 0 || color.aoStrength > 0
        case .route(.look(.grading)):
            return lighting.edgeDetectionEffect.enabled || lighting.convolutionEffect.enabled
        case .route(.look(.surface)):
            return display.surfaceEffect?.effect != nil || display.lightingMode == .simple
        case .route(.look(.atmosphere)):
            return lighting.glowEffect.enabled || lighting.bloomEffect.enabled
                || lighting.fogEffect.enabled
        case .route(.look(.motion)), .route(.look(.colorCycling)):
            return activeDynamicEffectCount > 0
        case .route(.input(.reactive)):
            return audioReactive.fractalAudioReactiveEnabled
        default:
            return false
        }
    }

    /// True when spherical inversion is warping space, or the sphere-projection
    /// option is actively layered on the Mandelbox — drives the Shape tab's
    /// active badge. Sphere projection only affects the Mandelbox fast path, so
    /// the badge ignores it on other fractal types (where it's a no-op).
    var isSphericalInversionActive: Bool {
        display.sphericalInversionMode != .off
            || (display.sphereProjectionEnabled && fractalType == .mandelbox)
    }

    var activeDynamicEffectCount: Int {
        var count = 0
        if lighting.gradientCycleEffect.enabled { count += 1 }
        if lighting.hueRotationEffect.enabled { count += 1 }
        if lighting.fogEffect.hueRotateEnabled { count += 1 }
        if lighting.pulseEffect.enabled { count += 1 }
        if LinearRailEffect.isSupportedOnThisPlatform, lighting.linearRailEffect.enabled { count += 1 }
        if orbitEnabled { count += 1 }
        if lighting.beatFlashEffect.enabled { count += 1 }
        if fractalType.supports(.polarRotation), lighting.polarRotationEffect.enabled { count += 1 }
        if fractalType.supports(.juliaDrift), lighting.juliaDriftEffect.enabled { count += 1 }
        return count
    }
}

/// The same dot is inline in wide rows and overlaid on compact buttons.
struct NavigationActivityDot: View {
    var body: some View {
        Circle()
            .fill(Color.green)
            .frame(width: 7, height: 7)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}

private struct NavigationActivityBadge: ViewModifier {
    @Environment(AppModel.self) private var appModel
    let target: AppNavigationTarget?

    func body(content: Content) -> some View {
        let active = appModel.controlStateStore.showsActivityDot(for: target)
        content
            .overlay(alignment: .topTrailing) {
                if active { NavigationActivityDot().padding(5) }
            }
            .accessibilityValue(active ? (target == .workspace(.shape) ? "Primitives active" : "Active") : "")
    }
}

extension View {
    func navigationActivityBadge(for target: AppNavigationTarget?) -> some View {
        modifier(NavigationActivityBadge(target: target))
    }
}
