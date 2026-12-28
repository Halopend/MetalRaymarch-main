import Foundation

/// How often the iPhone and iPad viewport draws, and how often a frame can
/// reach the screen. Apart from the view so it can be tested on a Mac.
enum ViewportFrameRate {
    /// The rate to ask the display for. iPhone stays at 60 unless generated
    /// frames need the refreshes in between: with 60, a generated frame takes
    /// the place of a rendered one instead of adding to it. (iPhone gives no
    /// app more than 60 without CADisableMinimumFrameDurationOnPhone.)
    static func preferred(isPhone: Bool, isCovered: Bool, prioritizesControls: Bool, interpolates: Bool) -> Int {
        if isCovered { return 10 }
        if isPhone { return interpolates ? 120 : 60 }
        return prioritizesControls ? 60 : 120
    }

    /// The rate the display can really reach. Low Power Mode and a hot device
    /// hold ProMotion to 60; a pair paced for 120 would then queue up.
    static func reachable(panelMaximum: Int, preferred: Int, lowPower: Bool, hot: Bool) -> Int {
        let rate = max(min(panelMaximum, preferred), 1)
        return lowPower || hot ? min(rate, 60) : rate
    }
}
