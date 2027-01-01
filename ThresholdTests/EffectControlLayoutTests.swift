import Foundation
import Testing
@testable import Threshold

@Suite("Effect control layout: sections and groups")
struct EffectControlLayoutTests {
    private func layout(_ source: String) -> EffectControlLayout.ParseResult {
        EffectControlLayout.parse(source, params: FormulaPragmaParser.parse(source).params)
    }

    /// A source with no layout lines is one unnamed list in declaration order.
    @Test func plainSourceIsOneList() {
        let result = layout("""
        // @param 1 "B" default=0 min=0 max=1
        // @param 0 "A" default=0 min=0 max=1
        // @param 2 "Hidden" default=0 min=0 max=1 hidden
        """)
        #expect(result.diagnostics.isEmpty)
        #expect(result.layout.sections == [.init(title: nil, items: [.parameter(1), .parameter(0)])])
        #expect(!result.layout.usesTabs)
    }

    /// Sections split the controls; a group sits where its line is and takes
    /// its parameters out of the plain rows.
    @Test func sectionsAndGroupsPlaceEveryParameterOnce() {
        let result = layout("""
        // @param 0 "Amount" default=0 min=0 max=1
        // @section "Look"
        // @group "Finish" pad x=2 y=1 gradient=metal
        // @param 1 "Metal" default=0 min=0 max=1
        // @param 2 "Rough" default=0 min=0 max=1
        // @param 3 "Shine" default=0 min=0 max=1
        // @section "Colour"
        // @param 4 "R" default=0 min=0 max=1
        // @param 5 "G" default=0 min=0 max=1
        // @param 6 "B" default=0 min=0 max=1
        // @group "Tint" color r=4 g=5 b=6
        // @param 7 "On" default=0 min=0 max=1 bool
        """)
        #expect(result.diagnostics.isEmpty)
        #expect(result.layout.leading == [.parameter(0)])
        #expect(result.layout.usesTabs)
        #expect(result.layout.named.map(\.title) == ["Look", "Colour"])
        #expect(result.layout.named[0].items == [
            .pad(.init(title: "Finish", x: 2, y: 1, gradient: .metal)), .parameter(3)])
        #expect(result.layout.named[1].items == [
            .color(.init(title: "Tint", red: 4, green: 5, blue: 6)), .parameter(7)])
        #expect(result.layout.sections.flatMap(\.items).flatMap(\.indices).sorted() == Array(0...7))
    }

    /// A line that can't be used is a warning and its parameters stay plain rows.
    @Test func unusableLinesWarnAndFallBack() {
        let result = layout("""
        // @section
        // @section "One"
        // @section "One"
        // @param 0 "A" default=0 min=0 max=1
        // @param 1 "Switch" default=0 min=0 max=1 bool
        // @group "Bad" pad x=0 y=1
        // @group "Missing" pad x=0 y=9
        // @group "Same" pad x=0 y=0
        // @group "Odd" dial x=0
        // @group "Plain" pad x=0 y=2 gradient=rainbow
        // @param 2 "C" default=0 min=0 max=1
        // @group "Taken" pad x=2 y=0
        // @groups are described above
        """)
        #expect(result.diagnostics.count == 8)
        #expect(result.diagnostics.allSatisfy { $0.severity == .warning })
        #expect(result.layout.sections == [.init(title: "One", items: [
            .parameter(1), .pad(.init(title: "Plain", x: 0, y: 2, gradient: .none))])])
        #expect(!result.layout.usesTabs)
    }

    /// Two parameters can be the ends of one bar.
    @Test func rangesTakeTwoParameters() {
        let result = layout("""
        // @group "Depth Range" range min=0 max=1
        // @group "Half" range min=2
        // @param 0 "Start" default=1 min=0 max=10
        // @param 1 "End" default=3 min=0 max=10
        // @param 2 "Other" default=1 min=0 max=10
        """)
        #expect(result.diagnostics.count == 1)
        #expect(result.layout.leading == [.range(.init(title: "Depth Range", lower: 0, upper: 1)), .parameter(2)])
    }

    /// A pad can span part of its parameters' ranges.
    @Test func padsCanSpanPartOfARange() {
        let result = layout("""
        // @param 0 "A" default=1 min=-10 max=30
        // @param 1 "B" default=1 min=-10 max=30
        // @group "Part" pad x=0 y=1 x-range=0:4 y-range=5:2
        """)
        #expect(result.diagnostics.count == 1)
        #expect(result.layout.sections.flatMap(\.items) == [.pad(.init(title: "Part", x: 0, y: 1, gradient: .none, xRange: 0...4))])
    }

    /// The built-in Metallic: four tabs, three pads, one colour, every control placed once.
    @Test func metallicIsSectioned() {
        let metallic = BundledSurfaceEffects.metallic
        let result = EffectControlLayout.parse(metallic.metalSource, params: metallic.params)
        #expect(result.diagnostics.isEmpty)
        #expect(result.layout.leading.isEmpty)
        #expect(result.layout.named.map(\.title) == ["Material", "Studio Lights", "Studio", "Scene Lights"])
        let items = result.layout.sections.flatMap(\.items)
        #expect(items.flatMap(\.indices).sorted() == Array(0...15))
        #expect(items.filter { if case .pad = $0 { true } else { false } }.count == 3)
        #expect(items.filter { if case .color = $0 { true } else { false } }.count == 1)
        #expect(result.layout.named.map(\.items.count).max() == 4)
        // Use Scene Colors sits beside the Tint swatch, not above the tabs.
        #expect(result.layout.placesSceneColors)
        #expect(!BundledFilterEffects.godRays.controlLayout.placesSceneColors)
    }

    /// Every built-in atmosphere and filter lays out cleanly, with each visible control placed once.
    @Test func builtInAtmospheresAndFiltersLayOut() throws {
        for effect in BundledAtmosphereEffects.all + BundledFilterEffects.all {
            let result = EffectControlLayout.parse(effect.metalSource, params: effect.params)
            #expect(result.diagnostics.isEmpty, "\(effect.name)")
            #expect(result.layout.sections.flatMap(\.items).flatMap(\.indices).sorted()
                    == effect.params.filter { $0.isHidden != true }.map(\.index).sorted(), "\(effect.name)")
            #expect(effect.controlLayout == result.layout)
        }
        let rays = BundledFilterEffects.godRays.controlLayout
        #expect(rays.named.map(\.title) == ["Rays", "Look"])
        #expect(rays.named[1].items == [.color(.init(title: "Tint", red: 4, green: 5, blue: 6)), .parameter(8), .parameter(9)])
        #expect(BundledFilterEffects.kaleidoscope.controlLayout.sections.last?.items.last
                == .pad(.init(title: "Centre", x: 3, y: 4, gradient: .none, flipY: true)))
        #expect(BundledAtmosphereEffects.depthTint.controlLayout.sections.first?.items.first
                == .pad(.init(title: "Hues", x: 0, y: 1, gradient: .none)))
    }
}
