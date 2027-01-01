//
//  SpaceWarpEndlessRepeatTests.swift
//  ThresholdTests
//
//  `SpaceWarpOpValue.repeatsWithoutEnd` drives the March Bounds suggestion in
//  Acceleration: a stack that fills all of space makes every ray that misses
//  march to the view distance unless a bound stops it.
//

import Foundation
import Testing
@testable import Threshold

@Suite("Space warp endless repetition")
struct SpaceWarpEndlessRepeatTests {

    @Test func endlessRepetitionIsDetected() {
        var tiling = SpaceWarpOpValue(kind: .tiling); tiling.strength = 1
        #expect(tiling.repeatsWithoutEnd)
        tiling.axis = .zero                       // every axis stopped
        #expect(!tiling.repeatsWithoutEnd)
        var box = SpaceWarpOpValue(kind: .boxFold); box.strength = 1
        #expect(!box.repeatsWithoutEnd)
        box.p2 = 1                                // Hall of Mirrors
        #expect(box.repeatsWithoutEnd)
        var cox = SpaceWarpOpValue(kind: .coxeter); cox.strength = 1
        cox.p1 = 5; cox.p2 = 3
        #expect(!cox.repeatsWithoutEnd)           // finite group
        cox.p1 = 4; cox.p2 = 4
        #expect(cox.repeatsWithoutEnd)            // flat tiling
        var off = SpaceWarpOpValue(kind: .shells); off.isEnabled = false
        #expect(!off.repeatsWithoutEnd)
    }

    @Test func invalidHoneycombOrderFallsBackToTheFiniteFold() {
        var cox = SpaceWarpOpValue(kind: .coxeter); cox.strength = 1
        cox.p1 = 2; cox.p2 = 3; cox.axis.x = 4    // {2,3,4} builds no honeycomb
        #expect(!cox.repeatsWithoutEnd)
        cox.p1 = 4; cox.p2 = 3; cox.axis.x = 4    // {4,3,4}: the cube honeycomb
        #expect(cox.repeatsWithoutEnd)
    }
}
