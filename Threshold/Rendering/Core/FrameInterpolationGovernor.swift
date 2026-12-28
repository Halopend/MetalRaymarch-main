import Foundation

/// What frame interpolation is doing, for the control that turns it on.
enum FrameInterpolationStatus: String, Sendable {
    /// Turned off.
    case off
    /// Generating a frame between each rendered pair.
    case active
    /// On and undecided: no GPU time measured yet, the effect is still
    /// building, or the window is being resized.
    case standby
    /// On, but the settings exclude the Temporal path it rides on (Mac).
    case needsTemporal
    /// On, but this scene's Convolution effect moved it off the Temporal path (Mac).
    case convolution
    /// On, but it would show fewer frames, or too few more to be worth its delay.
    case gainsTooLittle
    /// On, but rendered frames are too far apart to fill in.
    case tooSlow
    /// On, but a filter layer moves the picture in ways the scene's motion
    /// does not describe (a kaleidoscope's mirrored wedges).
    case filterLayers
    /// On, but its textures could not be made at this size.
    case unavailable
    /// On, but the device asked for its memory back.
    case lowMemory

    /// Why it is on but not running; nil when off, running or undecided.
    var note: String? {
        switch self {
        case .off, .active, .standby: nil
        case .needsTemporal: String(localized: "Paused: needs Temporal and a Render Scale below 100%.")
        case .convolution: String(localized: "Paused: scenes with a Convolution effect use Edge AA.")
        case .gainsTooLittle: String(localized: "Paused: this scene would gain too little from it.")
        case .tooSlow: String(localized: "Paused: this scene renders too slowly to fill in.")
        case .filterLayers: String(localized: "Paused: this scene's filter layers reshape the picture.")
        case .unavailable: String(localized: "Paused: not available at this window size.")
        case .lowMemory: String(localized: "Paused: this device is short of memory. Turn it off and on to try again.")
        }
    }
}

/// Decides, from measured GPU time, whether frame interpolation is worth
/// running, and how long each shown frame stays up.
///
/// A pair of frames, one generated and one rendered, takes
/// `scene + interpolation` of GPU time, rounded up to whole display
/// refreshes. Without it one frame takes
/// `scene`. The gain is frames shown with it over frames shown without:
///
///     (1 + worth of a generated frame) x max(scene, refresh) / pair period
///
/// Interpolating halves the frames that are really rendered, and a generated
/// frame carries no new input or shape, so it counts for less than a rendered
/// one (`generatedFrameWorth`). The rounding decides most cases: a scene just
/// too slow for one refresh pairs up over two (so a 77 a second scene shows
/// 120), while one just too slow for two pairs over three and shows 80.
/// Where the gain is small it stands down and says so
/// (`FrameInterpolationStatus.gainsTooLittle`).
///
/// With MTLFXFrameInterpolator the interpolation cost 16 ms at 3024x1964 on
/// an M1 Pro, and a 120 a second scene fell to 56 shown; the reprojection
/// pass costs about 2 ms (Dec 2026).
///
/// Not every rendered frame gets a generated one: a cut is shown alone.
/// `pairShare` is the recent share that did.
///
/// The same scene measures slower while interpolating than without (13.5 ms
/// against 10.5 ms: two more passes and a second buffer in flight). The gain
/// compares against the scene as it would run without, so the ratio is
/// learned each time it engages and divided out.
struct FrameInterpolationGovernor {
    /// Whether interpolation also runs off the Temporal path. iPhone and iPad
    /// start on Edge AA at full resolution, so there it does, and the
    /// stand-down keeps it out of scenes it would not help. On the Mac it
    /// stays where it was before iPhone got it: there it never stands down,
    /// and on the other paths it only cost real frames. With a Convolution
    /// effect Cross Stem went from 58 rendered frames a second to 41 and 41
    /// generated, and Simple Scene from 12 to 11 and 11, a frame later
    /// (M1 Pro, Dec 2026).
    static var runsOffTemporal: Bool {
        #if os(macOS)
        false
        #else
        true
        #endif
    }

    /// Engage above this ratio of frames shown with it to frames shown
    /// without, stand down below the lower one. The gap, and the dwell, keep
    /// a scene near break-even from flipping back and forth.
    static let engageGain = 1.2
    static let standDownGain = 1.05
    static let dwell: TimeInterval = 1.0
    /// A pair costing more GPU time than this is a slideshow: the generated
    /// frame would sit between two unrelated images. Below the renderer's
    /// quarter-second cut, with room for the pair's rounding up to refreshes,
    /// so it stands down before every frame becomes a cut.
    static let tooSlowMs = 220.0
    /// Engaging also needs the gain to survive this much more scene time. The
    /// pair length steps by whole refreshes, so the gain drops at each step;
    /// a scene just under one would engage and stand down in turn.
    static let engageMargin = 1.08
    /// A changed pair length must hold this long before the pacing follows.
    static let pacingDwell: TimeInterval = 0.5
    /// What a generated frame counts for beside a rendered one.
    static let generatedFrameWorth = 0.7
    /// After engaging, the scene time settles for this long before it is
    /// compared with the time measured without.
    static let ratioSettle: TimeInterval = 0.75

    private(set) var engaged = false
    /// Display refreshes one generated + rendered pair spans. An odd count
    /// cannot be split evenly (three is one refresh and two), but holding
    /// every pair to an even count locked the display to 60, 30, ... shown
    /// frames a second on a 120 Hz screen, whatever the scene could do.
    private(set) var pairRefreshes = 2
    /// False until the first measured decision, which is taken at once: the
    /// dwell is for changing a decision, not for making it.
    private var decided = false
    private var decisionSince: TimeInterval?
    private var pacingCandidate = 2
    private var pacingSince: TimeInterval?
    /// Scene time while interpolating over scene time without; kept across
    /// stand-downs, since it belongs to the renderer more than to the scene.
    private(set) var engagedRatio = 1.0
    private var plainSceneMs = 0.0
    private var engagedAt: TimeInterval?

    /// Refreshes a pair needs: its GPU time (plus 1 ms of slack) rounded up
    /// to whole refreshes, and at least one for each of its two frames.
    static func pairRefreshes(sceneMs: Double, interpolationMs: Double, refreshMs: Double) -> Int {
        let refresh = max(refreshMs, 0.1)
        return max(2, Int(((sceneMs + interpolationMs + 1) / refresh).rounded(.up)))
    }

    /// How a pair's refreshes are shared: the generated frame gets the
    /// smaller half, the rendered one the rest.
    static func holds(pairRefreshes: Int) -> (generated: Int, rendered: Int) {
        let generated = max(1, pairRefreshes / 2)
        return (generated, max(1, pairRefreshes - generated))
    }

    /// How long before the rendered frame the generated one appears, as a
    /// share of the pair. An odd pair is not split in half, and a halfway
    /// image shown a third of the way through makes even motion lurch.
    static func generatedLead(pairRefreshes: Int) -> Double {
        let holds = holds(pairRefreshes: pairRefreshes)
        return Double(holds.generated) / Double(holds.generated + holds.rendered)
    }

    /// Frames shown with interpolation over frames shown without.
    static func gain(sceneMs: Double, interpolationMs: Double, refreshMs: Double,
                     plainFrameFloorMs: Double = 0, pairShare: Double = 1) -> Double {
        gain(plainMs: sceneMs, engagedMs: sceneMs, interpolationMs: interpolationMs,
                    refreshMs: refreshMs, plainFrameFloorMs: plainFrameFloorMs, pairShare: pairShare)
    }

    /// The same, for a scene that costs `engagedMs` while interpolating and
    /// `plainMs` without. `plainFrameFloorMs` is the shortest time between
    /// frames without interpolation, where that is longer than a refresh.
    static func gain(plainMs: Double, engagedMs: Double, interpolationMs: Double, refreshMs: Double,
                     plainFrameFloorMs: Double = 0, pairShare: Double = 1) -> Double {
        let refresh = max(refreshMs, 0.1)
        let pair = Double(pairRefreshes(sceneMs: engagedMs, interpolationMs: interpolationMs, refreshMs: refresh)) * refresh
        return (1 + generatedFrameWorth * min(max(pairShare, 0), 1)) * max(plainMs, refresh, plainFrameFloorMs) / pair
    }

    /// Call once per frame that could interpolate. `sceneMs` is the measured
    /// GPU time of the frame itself, in whichever state it is being rendered;
    /// while it is 0 (unmeasured) nothing is decided and the answer is
    /// `.standby`.
    mutating func update(sceneMs measuredMs: Double, interpolationMs: Double, refreshMs: Double,
                         plainFrameFloorMs: Double = 0, pairShare: Double = 1, now: TimeInterval) -> FrameInterpolationStatus {
        guard measuredMs > 0 else { return engaged ? .active : .standby }
        if engaged {
            if let since = engagedAt, now - since >= Self.ratioSettle, plainSceneMs > 0 {
                // Once, from the scene as it was just before engaging.
                engagedRatio = min(max(measuredMs / plainSceneMs, 1), 2)
                engagedAt = nil
            }
        } else {
            plainSceneMs = measuredMs
        }
        let plainMs = engaged ? measuredMs / engagedRatio : measuredMs
        let sceneMs = plainMs * engagedRatio
        let tooSlow = sceneMs + interpolationMs > Self.tooSlowMs
        let gain = Self.gain(plainMs: plainMs, engagedMs: sceneMs, interpolationMs: interpolationMs,
                             refreshMs: refreshMs, plainFrameFloorMs: plainFrameFloorMs, pairShare: pairShare)
        let marginGain = Self.gain(plainMs: plainMs * Self.engageMargin, engagedMs: sceneMs * Self.engageMargin,
                                   interpolationMs: interpolationMs, refreshMs: refreshMs,
                                   plainFrameFloorMs: plainFrameFloorMs, pairShare: pairShare)
        let wasEngaged = engaged
        let wanted = engaged ? (gain >= Self.standDownGain && !tooSlow)
            : (gain > Self.engageGain && marginGain >= Self.standDownGain && !tooSlow)
        if !decided {
            decided = true
            engaged = wanted
            decisionSince = nil
        } else if wanted == engaged {
            decisionSince = nil
        } else if let since = decisionSince {
            if now - since >= Self.dwell {
                engaged = wanted
                decisionSince = nil
            }
        } else {
            decisionSince = now
        }
        if engaged != wasEngaged { engagedAt = engaged ? now : nil }

        let refreshes = Self.pairRefreshes(sceneMs: sceneMs, interpolationMs: interpolationMs, refreshMs: refreshMs)
        if refreshes == pairRefreshes {
            pacingSince = nil
        } else if refreshes == pacingCandidate, let since = pacingSince {
            if now - since >= Self.pacingDwell {
                pairRefreshes = refreshes
                pacingSince = nil
            }
        } else {
            pacingCandidate = refreshes
            pacingSince = now
        }

        if engaged { return .active }
        return tooSlow ? .tooSlow : .gainsTooLittle
    }

    /// Interpolation was switched off or lost its path: decide afresh next time.
    mutating func reset() {
        engaged = false
        engagedAt = nil
        decided = false
        decisionSince = nil
        pacingSince = nil
    }
}
