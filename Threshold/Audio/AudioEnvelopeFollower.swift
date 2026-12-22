//
//  AudioEnvelopeFollower.swift
//  Threshold
//
//  Display-cadence attack/decay smoothing shared by every PCM capture source
//  (microphone, system audio). One implementation keeps the feel of the
//  visuals identical whichever source is feeding the analysis core.
//

import Foundation

struct AudioEnvelopeFollower {
    private(set) var level: Float = 0
    private(set) var bassLevel: Float = 0
    private(set) var midLevel: Float = 0
    private(set) var trebleLevel: Float = 0
    private(set) var onsetLevel: Float = 0

    private var lastTickTime: TimeInterval = 0
    // Time constants (seconds): fast attack so hits land, slower decay so the
    // fall reads smooth at display rate.
    private let attackTau: Float = 0.03
    private let bandDecayTau: Float = 0.15
    private let overallDecayTau: Float = 0.25
    private let onsetDecaySpeed: Float = 6.0   // linear fall per second — reads as a discrete hit

    /// Apply attack/decay smoothing toward the core's latest feature targets.
    /// Onset is consumed on read (max-accumulated in the core), so a transient
    /// that lands between ticks is never dropped.
    mutating func tick(core: AudioAnalysisCore, isCapturing: Bool, at now: TimeInterval) {
        // Idle fast path: once capture is inactive and every envelope has
        // decayed below audibility, snap to zero and skip the core lock and
        // exp() smoothing entirely. The exponential decay never quite reaches
        // zero on its own, so the snap is also what terminates it. An idle
        // (never-started) source pays nothing here beyond these comparisons.
        if !isCapturing,
           level < 1e-4, bassLevel < 1e-4, midLevel < 1e-4,
           trebleLevel < 1e-4, onsetLevel < 1e-4 {
            if level != 0 || bassLevel != 0 || midLevel != 0
                || trebleLevel != 0 || onsetLevel != 0 {
                level = 0
                bassLevel = 0
                midLevel = 0
                trebleLevel = 0
                onsetLevel = 0
            }
            lastTickTime = now
            return
        }

        let deltaTime = lastTickTime > 0 ? Float(now - lastTickTime) : Float(1.0 / 60.0)
        lastTickTime = now
        let dt = max(0.001, min(0.1, deltaTime))

        let targets = core.consumeTargets(now: now) ?? AudioAnalysisCore.Targets()

        let attackFactor = 1.0 - exp(-dt / attackTau)
        let overallDecayFactor = 1.0 - exp(-dt / overallDecayTau)
        let bandDecayFactor = 1.0 - exp(-dt / bandDecayTau)

        smooth(&level, target: targets.overall, attack: attackFactor, decay: overallDecayFactor)
        smooth(&bassLevel, target: targets.bass, attack: attackFactor, decay: bandDecayFactor)
        smooth(&midLevel, target: targets.mid, attack: attackFactor, decay: bandDecayFactor)
        smooth(&trebleLevel, target: targets.treble, attack: attackFactor, decay: bandDecayFactor)

        // Onset/"Drop": instant attack (snap to the spike), fast linear decay so
        // it reads as a discrete hit rather than a sustained level.
        if targets.onset > onsetLevel {
            onsetLevel = targets.onset
        } else {
            onsetLevel = max(0, onsetLevel - onsetDecaySpeed * dt)
        }
    }

    mutating func reset() {
        level = 0
        bassLevel = 0
        midLevel = 0
        trebleLevel = 0
        onsetLevel = 0
        lastTickTime = 0
    }

    private func smooth(_ current: inout Float, target: Float, attack: Float, decay: Float) {
        guard target.isFinite else { return }
        if !current.isFinite { current = 0 }
        current += (target - current) * (target > current ? attack : decay)
    }
}
