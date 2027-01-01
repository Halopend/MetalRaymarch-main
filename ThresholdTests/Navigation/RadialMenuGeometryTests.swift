import CoreGraphics
import Testing
@testable import Threshold

@Suite("Radial menu geometry")
struct RadialMenuGeometryTests {
    @Test("Window-drag hub remains centered on the radial anchor")
    @MainActor
    func windowDragHubUsesRadialAnchor() {
        let size = CGSize(width: 1_440, height: 640)
        let pointerAnchor = CGPoint(x: 900, y: 320)
        let handle = RadialMenu.windowDragHandleFrame(
            size: size,
            pointerAnchor: pointerAnchor
        )

        #expect(handle.midX == pointerAnchor.x)
        #expect(handle.midY == pointerAnchor.y)
    }

    @Test("Primary pills remain separated when revealed against the top edge")
    func primaryRingDoesNotOverlapAtTopEdge() {
        let positions = RadialMenuGeometry(curvature: 0.35).positions(
            count: 7,
            depth: 0,
            anchor: CGPoint(x: 1_220, y: 30),
            availableHeight: 768
        )

        #expect(positions.count == 7)
        #expect((positions.first?.y ?? 0) >= 30)
        expectMinimumVerticalSpacing(positions, minimum: 38)
    }

    @Test("Primary pills remain separated when revealed against the bottom edge")
    func primaryRingDoesNotOverlapAtBottomEdge() {
        let positions = RadialMenuGeometry(curvature: 1.35).positions(
            count: 7,
            depth: 0,
            anchor: CGPoint(x: 1_220, y: 738),
            availableHeight: 768
        )

        #expect((positions.last?.y ?? 768) <= 738)
        expectMinimumVerticalSpacing(positions, minimum: 38)
    }

    @Test("Branch rings stay compact around their parent pill")
    func branchRingStaysCompact() {
        let anchor = CGPoint(x: 520, y: 380)
        let children = RadialMenuGeometry(curvature: 0.82).positions(
            count: 5,
            depth: 1,
            anchor: anchor,
            availableHeight: 768,
            localBranch: true,
            branchBaseAngle: .pi
        )

        #expect(children.allSatisfy { $0.x < anchor.x })
        for child in children {
            let distance = hypot(child.x - anchor.x, child.y - anchor.y)
            // Distance from the parent grows past the arc radius only through
            // the vertical minimum-spacing stretch.
            #expect(distance >= RadialMenuGeometry.localBranchRadius * 0.9)
        }
        expectMinimumVerticalSpacing(children, minimum: 32)
    }

    @Test("Radial fan mirrors toward the open side of the screen")
    func radialFanMirrorsHorizontally() {
        let geometry = RadialMenuGeometry(curvature: 0.82)
        let anchor = CGPoint(x: 700, y: 380)
        let left = geometry.positions(
            count: 5,
            depth: 0,
            anchor: anchor,
            availableHeight: 768,
            opensLeft: true
        )
        let right = geometry.positions(
            count: 5,
            depth: 0,
            anchor: anchor,
            availableHeight: 768,
            opensLeft: false
        )

        #expect(left.allSatisfy { $0.x < anchor.x })
        #expect(right.allSatisfy { $0.x > anchor.x })
        #expect(zip(left, right).allSatisfy { pair in
            abs(pair.0.y - pair.1.y) < 0.001
        })
    }

    @Test("Bifurcated radial fan forms horizontal pairs")
    func bifurcatedFanFormsHorizontalPairs() {
        let anchor = CGPoint(x: 700, y: 380)
        let positions = RadialMenuGeometry(curvature: 0.82).positions(
            count: 7,
            depth: 0,
            anchor: anchor,
            availableHeight: 768,
            opensLeft: true,
            bifurcates: true
        )

        #expect(positions.count == 7)
        #expect(positions.enumerated().allSatisfy { index, point in
            index.isMultiple(of: 2) ? point.x < anchor.x : point.x > anchor.x
        })
        #expect(positions.allSatisfy {
            abs($0.x - anchor.x) <= RadialMenuGeometry.primaryRadius + 0.001
        })
        for rowStart in stride(from: 0, to: positions.count - 1, by: 2) {
            #expect(abs(positions[rowStart].y - positions[rowStart + 1].y) < 0.001)
        }
    }

    @Test("Hierarchy levels occupy exact concentric arcs")
    func hierarchyLevelsUseConcentricArcs() {
        let geometry = RadialMenuGeometry(curvature: 0.82)
        let center = CGPoint(x: 700, y: 380)

        for depth in 1...2 {
            let radius = RadialMenuGeometry.primaryRadius
                + CGFloat(depth) * RadialMenuGeometry.concentricRingStep
            let points = geometry.concentricPositions(
                count: depth == 1 ? 5 : 8,
                anchor: center,
                radius: radius,
                baseAngle: .pi,
                sliderRing: depth == 2
            )

            #expect(points.allSatisfy { point in
                abs(hypot(point.x - center.x, point.y - center.y) - radius) < 0.001
            })
        }
    }

    private func expectMinimumVerticalSpacing(_ positions: [CGPoint], minimum: CGFloat) {
        for pair in zip(positions, positions.dropFirst()) {
            #expect(pair.1.y - pair.0.y >= minimum - 0.001)
        }
    }
}

/// Hover exits can be dropped by the system, so the dwell state machine
/// reconciles from enters alone: every enter either re-arms or disarms —
/// never leaves a stale dwell armed to fire under a stationary pointer.
@Suite("Radial menu hover dwell policy")
struct RadialHoverDwellPolicyTests {
    private func response(
        nodeID: String,
        isBranch: Bool = true,
        depth: Int = 0,
        path: [String] = [],
        suspendsHoverNavigation: Bool = false
    ) -> RadialHoverDwellPolicy.EnterResponse {
        RadialHoverDwellPolicy.enterResponse(
            nodeID: nodeID,
            isBranch: isBranch,
            depth: depth,
            path: path,
            suspendsHoverNavigation: suspendsHoverNavigation
        )
    }

    @Test("Unselected branches arm; first discovery uses the short dwell")
    func unselectedBranchArms() {
        #expect(response(nodeID: "root.shape")
            == .arm(dwell: RadialHoverDwellPolicy.selectDwell))
        #expect(response(nodeID: "shape.transform", depth: 1, path: ["root.shape"])
            == .arm(dwell: RadialHoverDwellPolicy.selectDwell))
    }

    @Test("Switching a parent with a visible child ring widens the intent window")
    func parentSwitchUsesWideDwell() {
        #expect(response(
            nodeID: "shape.transform",
            depth: 1,
            path: ["root.shape", "shape.parameters"]
        ) == .arm(dwell: RadialHoverDwellPolicy.parentSwitchDwell))
    }

    @Test("Receded branches remain hover targets")
    func recededBranchesRemainInteractive() {
        #expect(RadialHoverDwellPolicy.recededSiblingOpacity > 0.5)
    }

    @Test("Enters that must not navigate disarm a stale dwell instead of ignoring it")
    func nonNavigatingEntersDisarm() {
        // Leaf pills: a crossed sibling branch must not steal the ring after
        // the pointer settles on a leaf whose exit event was dropped.
        #expect(response(nodeID: "root.leaf", isBranch: false) == .disarm)

        // Slider pills — the reported repro: sweep from a slider across a
        // sibling branch and back within the dwell window.
        #expect(response(
            nodeID: "slider.shape.power",
            isBranch: false,
            depth: 2,
            path: ["root.shape", "shape.parameters"]
        ) == .disarm)

        // The branch already selected at its depth re-enters without re-arming.
        #expect(response(
            nodeID: "shape.parameters",
            depth: 1,
            path: ["root.shape", "shape.parameters"]
        ) == .disarm)

        // Shift-peek suspension disarms everything, including fresh branches.
        #expect(response(nodeID: "root.shape", suspendsHoverNavigation: true) == .disarm)
    }
}
