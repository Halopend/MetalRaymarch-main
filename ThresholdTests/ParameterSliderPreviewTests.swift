import Foundation
import Testing
@testable import Threshold

@MainActor
@Suite("Parameter slider preview")
struct ParameterSliderPreviewTests {
    @Test("Only the edited card's preview stays visible, and only with its own slider")
    func companionScope() {
        let preview = ParameterSliderPreview()
        let slider = UUID(), own = UUID(), other = UUID(), unrelated = UUID()
        let row = CGRect(x: 0, y: 20, width: 100, height: 10)
        let grid = CGRect(x: 0, y: 0, width: 100, height: 20)
        let otherRow = row.offsetBy(dx: 0, dy: 100)
        let frames = [slider: row, own: grid, other: grid.offsetBy(dx: 0, dy: 50),
                      unrelated: otherRow]
        preview.setEditing(true, for: slider, companion: own)
        #expect(preview.isCompanion(own))
        #expect(!preview.isCompanion(other))
        #expect(preview.focusedFrames(in: frames).sorted { $0.minY < $1.minY } == [grid, row])
        #expect(preview.fallbackRows(in: frames).isEmpty)
        #expect(preview.fallbackRows(in: [slider: row]) == [own: row])
        #expect(preview.fallbackRows(in: [own: grid]).isEmpty)
        #expect(preview.focusedFrames(in: [slider: row]) == [row])
        #expect(preview.focusedFrames(in: [own: grid]).isEmpty)

        preview.setEditing(true, for: unrelated)
        #expect(preview.focusedFrames(in: frames.filter { $0.key != slider }) == [otherRow])
        preview.setEditing(false, for: slider)
        #expect(!preview.isCompanion(own))
        #expect(preview.fallbackRows(in: frames).isEmpty)
        #expect(preview.focusedFrames(in: frames) == [otherRow])
    }

    @Test("A floating grid fits above or below the active row inside the scrolled area")
    func floatingGridPlacement() throws {
        let viewport = CGRect(x: 24, y: 100, width: 300, height: 240)
        let row = CGRect(x: 40, y: 210, width: 268, height: 32)
        let top = row.offsetBy(dx: 0, dy: -104)
        let above = try #require(FloatingTransformGrids.placement(for: row, side: 44, in: viewport, avoiding: [row]))
        let below = try #require(FloatingTransformGrids.placement(for: top, side: 44, in: viewport, avoiding: [top]))
        #expect(viewport.contains(above) && viewport.contains(below))
        #expect(above.maxY < row.minY && above.minX == row.minX)
        #expect(below.minY > top.maxY && below.minX == top.minX)
        let flipped = try #require(FloatingTransformGrids.placement(for: row, side: 44, in: viewport, avoiding: [above]))
        #expect(flipped.minY > row.maxY)
        #expect(FloatingTransformGrids.placement(for: row, side: 44, in: row, avoiding: []) == nil)
        #expect(FloatingTransformGrids.placement(for: row.offsetBy(dx: 0, dy: 300), side: 44,
                                                in: viewport, avoiding: []) == nil)
    }

    @Test("Overlapping drags keep each active preview once and release it independently")
    func sharedAndSeparateCompanions() {
        let preview = ParameterSliderPreview()
        let first = UUID(), second = UUID(), third = UUID()
        let card = UUID(), anotherCard = UUID()
        let frames = Dictionary(uniqueKeysWithValues: [first, second, third, card, anotherCard].map { ($0, CGRect.zero) })
        preview.setEditing(true, for: first, companion: card)
        preview.setEditing(true, for: second, companion: card)
        preview.setEditing(true, for: third, companion: anotherCard)
        #expect(preview.focusedFrames(in: frames).count == 5)
        preview.setEditing(false, for: first)
        #expect(preview.isCompanion(card))
        #expect(preview.focusedFrames(in: frames).count == 4)
        preview.setEditing(false, for: second)
        #expect(!preview.isCompanion(card))
        #expect(preview.isCompanion(anotherCard))
        #expect(preview.focusedFrames(in: frames).count == 2)
        preview.setEditing(false, for: third)
        #expect(preview.focusedFrames(in: frames).isEmpty)
    }

    @Test("Ending one touch keeps the preview until the other touch ends")
    func overlappingTouches() {
        let preview = ParameterSliderPreview()
        let first = UUID()
        let second = UUID()
        preview.setEditing(true, for: first)
        preview.setEditing(true, for: second)
        preview.setEditing(false, for: first)
        #expect(preview.isAdjusting)
        preview.setEditing(false, for: second)
        #expect(!preview.isAdjusting)
    }

    @Test("Duplicate begin and cancellation edges cannot strand or clear another touch")
    func repeatedLifecycleEdges() {
        let preview = ParameterSliderPreview()
        let removedControl = UUID()
        let activeControl = UUID()
        preview.setEditing(true, for: removedControl)
        preview.setEditing(true, for: removedControl)
        preview.setEditing(false, for: removedControl)
        #expect(!preview.isAdjusting)

        preview.setEditing(true, for: activeControl)
        // A late touch-up after onDisappear must not affect a new control.
        preview.setEditing(false, for: removedControl)
        #expect(preview.isAdjusting)
        preview.setEditing(false, for: activeControl)
        #expect(!preview.isAdjusting)
    }
}
