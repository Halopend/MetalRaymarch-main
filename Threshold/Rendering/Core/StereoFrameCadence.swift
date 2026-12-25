import Foundation

/// Decides when Vision Pro should show each rendered frame twice.
///
/// The headset needs no generated frame for head motion: the compositor
/// corrects every shown frame to the current head pose, repeated ones too.
/// Interpolating between two frames, as the Mac and iPhone do, would add
/// delay to that. What a scene too slow for the display lacks is an even
/// rhythm: a frame that just misses its refresh is late by a whole one, some
/// frames and not others. Asking for half rate outright
/// (`LayerRenderer.minimumFrameRepeatCount`) gives each frame two refreshes
/// to render in, and the same time on screen.
struct StereoFrameCadence {
    /// Share of one refresh the GPU may use before frames start to miss.
    static let overBudget = 0.95
    /// Back to full rate only well under it, so a scene near the limit does
    /// not flip back and forth.
    static let underBudget = 0.80
    static let slowAfter: TimeInterval = 1.0
    static let fastAfter: TimeInterval = 2.0

    /// Extra refreshes each frame stays up: 0 or 1.
    private(set) var repeatCount = 0
    private var changeSince: TimeInterval?

    /// `gpuMs` is the filtered GPU time of a frame; nil while unmeasured,
    /// which keeps the rhythm it has.
    mutating func update(gpuMs: Double?, refreshInterval: TimeInterval?, now: TimeInterval) -> Int {
        guard let gpuMs, let refreshInterval, refreshInterval > 0 else {
            changeSince = nil
            return repeatCount
        }
        let load = gpuMs / (refreshInterval * 1000)
        let wantsChange = repeatCount == 0 ? load > Self.overBudget : load < Self.underBudget
        guard wantsChange else {
            changeSince = nil
            return repeatCount
        }
        let since = changeSince ?? now
        changeSince = since
        if now - since >= (repeatCount == 0 ? Self.slowAfter : Self.fastAfter) {
            repeatCount = 1 - repeatCount
            changeSince = nil
        }
        return repeatCount
    }
}
