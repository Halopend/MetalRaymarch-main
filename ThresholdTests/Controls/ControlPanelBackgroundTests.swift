import SwiftUI
import Testing
@testable import Threshold

@Suite("Panel background")
struct ControlPanelBackgroundTests {
    @Test("Custom colors retain their hex values, including abbreviated colors")
    func colorRoundTrip() throws {
        for (input, expected) in [("#242830", "#242830"), ("fc0", "#FFCC00"), ("00bbff", "#00BBFF")] {
            let rgb = try #require(ColorHex.rgb(from: input))
            #expect(ColorHex.string(from: rgb) == expected)
        }
        #expect(ColorHex.rgb(from: "invalid") == nil)
    }

    @Test("Foreground contrast accounts for the relative brightness of each color")
    func foregroundContrast() {
        #expect(ControlPanelBackground.scheme(for: .zero) == .dark)
        #expect(ControlPanelBackground.scheme(for: SIMD3(repeating: 1)) == .light)
        #expect(ControlPanelBackground.scheme(for: SIMD3(0, 0, 1)) == .dark)
        #expect(ControlPanelBackground.scheme(for: SIMD3(0, 1, 0)) == .light)
        #expect(ControlPanelBackground.scheme(for: SIMD3(repeating: 0.35)) == .dark)
        #expect(ControlPanelBackground.scheme(for: SIMD3(repeating: 0.65)) == .light)
    }

    @Test("Transparency is the inverse of the stored strength")
    func transparencyInvertsStrength() {
        nonisolated(unsafe) var strength = 0.25
        let transparency = ControlPanelBackground.transparency(of: Binding(get: { strength }, set: { strength = $0 }))
        #expect(transparency.wrappedValue == 0.75)
        transparency.wrappedValue = 0
        #expect(strength == 1)
    }

    @Test("Panel background searches lead to Display settings")
    func findPanelBackground() {
        for query in ["panel background", "background color", "background colour"] {
            let match = ControlFinderDestination.results(matching: query, on: .macOS).first
            #expect(match?.target == .route(.settings(.display)))
        }
    }
}
