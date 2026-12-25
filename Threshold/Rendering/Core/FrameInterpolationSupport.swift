import Foundation

/// The platform-independent rules frame interpolation needs on iPhone and
/// iPad, kept apart from the renderer so they can be tested on a Mac.
enum FrameInterpolationSupport {
    /// The rate frames can really reach the screen at, in frames a second.
    /// The panel's maximum is not enough: iPhone holds an app to 60 unless its
    /// Info.plist sets CADisableMinimumFrameDurationOnPhone, and Low Power
    /// Mode and a hot device cap ProMotion at 60 too. Pacing a pair on 120
    /// when the display runs at 60 would queue frames faster than they show.
    static func displayRate(panelMaximum: Int, preferred: Int, isPhone: Bool,
                            phoneAllowsHighRate: Bool, lowPower: Bool, hot: Bool) -> Int {
        var rate = max(panelMaximum, 1)
        if preferred > 0 { rate = min(rate, preferred) }
        if (isPhone && !phoneAllowsHighRate) || lowPower || hot { rate = min(rate, 60) }
        return rate
    }

    /// Memory for the textures interpolation adds: three images at display
    /// size, and motion at render size (the 8x8 block texture is negligible).
    static func requiredBytes(displayWidth: Int, displayHeight: Int, bytesPerPixel: Int,
                              renderWidth: Int, renderHeight: Int) -> Int {
        3 * displayWidth * displayHeight * bytesPerPixel + renderWidth * renderHeight * 4
    }

    /// Left free after those textures, for the rest of the app. A first guess,
    /// not tuned on a device.
    static let memoryReserveBytes = 256 << 20

    static func memoryAllows(availableBytes: Int, requiredBytes: Int) -> Bool {
        availableBytes >= requiredBytes + memoryReserveBytes
    }

    /// A pause longer than this is not motion to fill in.
    static let longestInterval = 0.25

    /// Whether this frame must not be blended with the last one. The temporal
    /// upscaler reports its own resets; other paths have only the request.
    static func isCut(interval: Double, onTemporalPath: Bool, temporalReset: Bool, resetRequested: Bool) -> Bool {
        interval > longestInterval || (onTemporalPath ? temporalReset : resetRequested)
    }
}
