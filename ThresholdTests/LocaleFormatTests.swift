import Foundation
import Testing
@testable import Threshold

/// Region formatting comes from Foundation's CLDR data, so these check the
/// parts that matter (decimal mark, digits, unit) rather than exact spacing,
/// which CLDR revises between OS releases.
@Suite("Locale formatting")
struct LocaleFormatTests {
    @Test("Separators and units follow the region")
    func units() {
        let length = LocaleFormat.length(meters: 2.5)
        let ms = LocaleFormat.milliseconds(16.7)
        let decimal = Locale.current.decimalSeparator ?? "."
        #expect(length.contains("2\(decimal)5"))
        #expect(length.contains("m"))
        #expect(ms.contains("16\(decimal)7"))
        #expect(ms.contains("ms"))
    }

    @Test("Durations")
    func durations() {
        #expect(LocaleFormat.clock(seconds: 65).hasSuffix("05"))
        #expect(LocaleFormat.clock(seconds: 0).hasSuffix("00"))
        #expect(LocaleFormat.compactDuration(125).contains("5"))
        #expect(!LocaleFormat.seconds(.nan).isEmpty)
    }

    @Test("Sequence arrows point the reading way")
    func sequence() {
        #expect([" → ", " ← "].contains(LocaleFormat.sequenceSeparator))
    }
}
