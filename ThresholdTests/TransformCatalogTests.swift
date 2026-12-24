import Testing
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif
@testable import Threshold

@Suite("Add Transform catalog: chips, search and tiles")
struct TransformCatalogTests {
    private let all = TransformCatalogEntry.all(kinds: SpaceWarpKind.allCases)

    @Test("Chips follow the family order, end with the global systems, and skip empty families")
    func chips() {
        let full = TransformCatalogListing(entries: all, chip: nil, query: "")
        #expect(full.chips == WarpFamily.allCases.map(TransformCatalogSection.family) + [.systems])
        #expect(full.entries.count == all.count)
        #expect(full.showsHeadings)

        let unlocked = TransformCatalogEntry.all(kinds: [.rotate, .mirror])
        let partial = TransformCatalogListing(entries: unlocked, chip: nil, query: "")
        #expect(partial.chips == [.family(.mirror), .family(.rigid), .systems])
        #expect(partial.groups.map(\.section) == partial.chips)
    }

    @Test("A chip shows one family without a heading")
    func chipFilter() {
        let listing = TransformCatalogListing(entries: all, chip: .family(.rigid), query: "")
        #expect(listing.entries == [.kind(.rotate), .kind(.translate)])
        #expect(!listing.showsHeadings)

        let systems = TransformCatalogListing(entries: all, chip: .systems, query: "  ")
        #expect(systems.entries == TransformSpaceSystem.allCases.map(TransformCatalogEntry.system))
    }

    @Test("A chip for a family with nothing to add falls back to every family")
    func staleChip() {
        let unlocked = TransformCatalogEntry.all(kinds: [.rotate])
        let listing = TransformCatalogListing(entries: unlocked, chip: .family(.mirror), query: "")
        #expect(listing.chip == nil)
        #expect(listing.entries == unlocked)
    }

    @Test("Search covers every family, overrides the chip, and matches a family's name")
    func search() {
        let name = SpaceWarpKind.kaleidoscope.displayName
        let byName = TransformCatalogListing(entries: all, chip: .family(.rigid), query: " \(name.lowercased()) ")
        #expect(byName.chip == nil)
        #expect(byName.entries.contains(.kind(.kaleidoscope)))
        #expect(!byName.entries.contains(.kind(.rotate)))
        #expect(byName.showsHeadings)

        let family = WarpFamily.spaceCutting
        let byFamily = TransformCatalogListing(entries: all, chip: nil, query: family.title)
        #expect(Set(byFamily.entries).isSuperset(of: all.filter { $0.section == .family(family) }))

        #expect(TransformCatalogListing(entries: all, chip: nil, query: "zzzz").entries.isEmpty)
    }

    @Test("Arrow keys start at the first tile and stop at the ends")
    func arrowKeys() {
        let entries = TransformCatalogListing(entries: all, chip: nil, query: "").entries
        #expect(TransformCatalogListing.moved(from: nil, by: 1, in: entries) == entries[0])
        #expect(TransformCatalogListing.moved(from: entries[0], by: 4, in: entries) == entries[4])
        #expect(TransformCatalogListing.moved(from: entries[0], by: -1, in: entries) == entries[0])
        #expect(TransformCatalogListing.moved(from: entries.last, by: 4, in: entries) == entries.last)
        #expect(TransformCatalogListing.moved(from: nil, by: 1, in: []) == nil)
    }

    @Test("Every tile has its own icon, a name and a tagline")
    func tiles() {
        #expect(Set(all.map(\.icon)).count == all.count)
        for entry in all {
            #if canImport(AppKit)
            #expect(NSImage(systemSymbolName: entry.icon, accessibilityDescription: nil) != nil, "\(entry)")
            #elseif canImport(UIKit)
            #expect(UIImage(systemName: entry.icon) != nil, "\(entry)")
            #endif
            #expect(!entry.title.isEmpty, "\(entry)")
            #expect(!entry.tagline.isEmpty, "\(entry)")
        }
    }

    @Test("The grid stays at rest until the icon has faded out")
    @MainActor func iconFadesBeforeTheAnimation() {
        #expect(TransformIconFace.fade == 0.3)
        for time in [0, 0.15, 0.3] {
            #expect(TransformIconFace.gridProgress(at: time, afterIcon: true) == 0)
        }
        #expect(TransformIconFace.gridProgress(at: 1, afterIcon: true) > 0)
        #expect(TransformIconFace.gridProgress(at: 1, afterIcon: false)
            > TransformIconFace.gridProgress(at: 1, afterIcon: true))
    }
}
