//
//  EffectControlLayout.swift
//  Threshold
//
//  How an effect's controls are laid out, read from comment lines in its
//  source beside the `// @param` ones:
//
//      // @section "Studio Lights"
//      // @group "Finish" pad x=1 y=0 gradient=metal
//      // @group "Tint" color r=4 g=5 b=6
//      // @group "Centre" pad x=3 y=4 flip-y
//      // @group "Fold" pad x=0 y=1 x-range=0:4 y-range=0:2
//      // @group "Depth Range" range min=4 max=5
//
//  A section is a larger set of loosely related controls: with two or more,
//  each is a tab. A group is a few controls so tightly tied they are edited as
//  one: two on a 2D pad or as the ends of a range bar, or three as a colour. Everything after a `@section`
//  line belongs to it, in source order; a group sits where its line is and
//  takes its parameters out of the plain rows.
//
//  Display only. Parameter indices, values, presets, baking and saved scenes
//  do not change, a source with none of these lines lays out as one list, and
//  a line that can't be used is reported and skipped, never fatal.
//

import Foundation

struct EffectControlLayout: Equatable, Sendable {

    /// The background of a 2D pad, hinting at what each side gives.
    enum PadGradient: String, CaseIterable, Sendable {
        case none
        case metal
        case warmCool = "warm-cool"
        case darkLight = "dark-light"
        case hue
    }

    struct Pad: Equatable, Sendable {
        var title: String
        var x: Int
        var y: Int
        var gradient: PadGradient
        /// Up lowers `y`: for a value measured down from the top, like a
        /// position on the image.
        var flipY = false
        /// The part of each parameter's range the pad spans, where the whole of
        /// it is too coarse to drag; nil for all of it.
        var xRange: ClosedRange<Float>? = nil
        var yRange: ClosedRange<Float>? = nil
    }

    struct ColorGroup: Equatable, Sendable {
        var title: String
        var red: Int
        var green: Int
        var blue: Int
        /// The scene's palette can stand in for this colour: the effect's
        /// Use Scene Colors switch is drawn beside it.
        var offersSceneColors = false
    }

    /// A lowest and a highest value on one bar.
    struct Range: Equatable, Sendable {
        var title: String
        var lower: Int
        var upper: Int
    }

    enum Item: Equatable, Sendable, Identifiable {
        case parameter(Int)
        case pad(Pad)
        case color(ColorGroup)
        case range(Range)

        var id: String {
            switch self {
            case .parameter(let index): "p\(index)"
            case .pad(let pad): "pad\(pad.x).\(pad.y)"
            case .color(let color): "color\(color.red).\(color.green).\(color.blue)"
            case .range(let range): "range\(range.lower).\(range.upper)"
            }
        }

        /// The parameters this item edits.
        var indices: [Int] {
            switch self {
            case .parameter(let index): [index]
            case .pad(let pad): [pad.x, pad.y]
            case .color(let color): [color.red, color.green, color.blue]
            case .range(let range): [range.lower, range.upper]
            }
        }
    }

    struct Section: Equatable, Sendable, Identifiable {
        /// Nil for controls declared before the first `@section` line.
        var title: String?
        var items: [Item]
        var id: String { title ?? "" }
    }

    var sections: [Section]

    /// Controls before the first `@section`: shown above the tabs, always.
    var leading: [Item] { sections.first { $0.title == nil }?.items ?? [] }
    /// The named sections, in source order.
    var named: [Section] { sections.filter { $0.title != nil } }
    /// A colour group carries the Use Scene Colors switch, so the panel shows no other.
    var placesSceneColors: Bool {
        sections.contains { $0.items.contains { if case .color(let color) = $0 { color.offersSceneColors } else { false } } }
    }
    /// Two or more named sections are tabs; one is only a heading.
    var usesTabs: Bool { named.count >= 2 }

    // MARK: - Parsing

    struct ParseResult: Sendable {
        var layout: EffectControlLayout
        /// Lines that could not be used, as warnings: layout never blocks a compile.
        var diagnostics: [FormulaPragmaDiagnostic]
    }

    /// The layout for `source`, placing every visible parameter in `params`
    /// exactly once. Parameters with no `@param` line of their own (a legacy
    /// params array) follow the declared ones.
    static func parse(_ source: String, params: [FormulaParamDescriptor]) -> ParseResult {
        let visible = params.filter { $0.isHidden != true }
        let byIndex = Dictionary(visible.map { ($0.index, $0) }, uniquingKeysWith: { first, _ in first })
        var sections = [Section(title: nil, items: [])]
        var diagnostics: [FormulaPragmaDiagnostic] = []
        var placed = Set<Int>()
        var grouped = Set<Int>()
        var titles = Set<String>()

        func warn(_ line: Int, _ message: String) {
            diagnostics.append(.init(line: line, severity: .warning, message: message))
        }

        for (offset, rawLine) in source.components(separatedBy: "\n").enumerated() {
            let line = offset + 1
            guard let (keyword, body) = directive(in: rawLine) else { continue }
            switch keyword {
            case "param":
                var scanner = body
                guard let index = leadingInteger(&scanner), byIndex[index] != nil, placed.insert(index).inserted else { continue }
                sections[sections.count - 1].items.append(.parameter(index))

            case "section":
                var scanner = body
                guard let title = quoted(&scanner), !title.isEmpty else {
                    warn(line, String(localized: "@section needs a name in quotes; ignored."))
                    continue
                }
                guard titles.insert(title).inserted else {
                    warn(line, String(localized: "Section “\(title)” is already declared; this line is ignored."))
                    continue
                }
                sections.append(Section(title: title, items: []))

            case "group":
                var scanner = body
                guard let title = quoted(&scanner), !title.isEmpty else {
                    warn(line, String(localized: "@group needs a name in quotes; ignored."))
                    continue
                }
                let words = scanner.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
                guard let kind = words.first else {
                    warn(line, String(localized: "@group “\(title)” needs a kind: pad, color or range."))
                    continue
                }
                var values: [String: String] = [:]
                for word in words.dropFirst() {
                    let parts = word.split(separator: "=", maxSplits: 1).map(String.init)
                    if parts.count == 2 { values[parts[0]] = parts[1] }
                }
                let item: Item
                switch kind {
                case "pad":
                    guard let x = values["x"].flatMap(Int.init), let y = values["y"].flatMap(Int.init) else {
                        warn(line, String(localized: "A pad group needs x= and y= parameter indices; ignored."))
                        continue
                    }
                    var gradient = PadGradient.none
                    if let name = values["gradient"] {
                        if let known = PadGradient(rawValue: name) {
                            gradient = known
                        } else {
                            warn(line, String(localized: "Unknown pad gradient “\(name)”; drawn plain."))
                        }
                    }
                    func range(_ key: String) -> ClosedRange<Float>? {
                        guard let text = values[key] else { return nil }
                        let ends = text.split(separator: ":").compactMap { Float($0) }
                        guard ends.count == 2, ends[0].isFinite, ends[1].isFinite, ends[0] < ends[1] else {
                            warn(line, String(localized: "\(key) needs two numbers such as 0:4, the lower one first; the pad spans the whole range."))
                            return nil
                        }
                        return ends[0]...ends[1]
                    }
                    item = .pad(Pad(title: title, x: x, y: y, gradient: gradient, flipY: words.contains("flip-y"),
                                    xRange: range("x-range"), yRange: range("y-range")))
                case "color", "colour":
                    guard let r = values["r"].flatMap(Int.init), let g = values["g"].flatMap(Int.init),
                          let b = values["b"].flatMap(Int.init) else {
                        warn(line, String(localized: "A color group needs r=, g= and b= parameter indices; ignored."))
                        continue
                    }
                    item = .color(ColorGroup(title: title, red: r, green: g, blue: b, offersSceneColors: words.contains("scene-colors")))
                case "range":
                    guard let lower = values["min"].flatMap(Int.init), let upper = values["max"].flatMap(Int.init) else {
                        warn(line, String(localized: "A range group needs min= and max= parameter indices; ignored."))
                        continue
                    }
                    item = .range(Range(title: title, lower: lower, upper: upper))
                default:
                    warn(line, String(localized: "Unknown @group kind “\(kind)”; use pad, color or range."))
                    continue
                }
                let indices = item.indices
                guard Set(indices).count == indices.count else {
                    warn(line, String(localized: "Group “\(title)” names the same parameter twice; ignored."))
                    continue
                }
                if let bad = indices.first(where: { index in
                    guard let parameter = byIndex[index] else { return true }
                    return !parameter.isContinuous || !(parameter.min < parameter.max)
                }) {
                    warn(line, String(localized: "Group “\(title)” needs slider parameters; @param \(bad) is missing, hidden or a switch. Ignored."))
                    continue
                }
                if case .color = item, let odd = indices.first(where: { byIndex[$0]?.min != 0 || byIndex[$0]?.max != 1 }) {
                    warn(line, String(localized: "A color group needs parameters that run from 0 to 1; @param \(odd) does not. “\(title)” is ignored."))
                    continue
                }
                if let taken = indices.first(where: grouped.contains) {
                    warn(line, String(localized: "@param \(taken) is already in another group; “\(title)” is ignored."))
                    continue
                }
                grouped.formUnion(indices)
                sections[sections.count - 1].items.append(item)

            default:
                continue
            }
        }

        // A group takes its parameters out of the plain rows, wherever they were declared.
        for index in sections.indices {
            sections[index].items.removeAll { item in
                if case .parameter(let parameter) = item { return grouped.contains(parameter) }
                return false
            }
        }
        // Parameters with no line of their own keep their place at the end.
        let unplaced = visible.map(\.index).filter { !placed.contains($0) && !grouped.contains($0) }.sorted()
        if !unplaced.isEmpty {
            sections[sections.count - 1].items.append(contentsOf: unplaced.map(Item.parameter))
        }
        sections.removeAll { $0.items.isEmpty }
        return ParseResult(layout: EffectControlLayout(sections: sections), diagnostics: diagnostics)
    }

    // MARK: - Scanning

    /// `("section", rest)` for a `// @section …` comment line. Word-bounded
    /// like `@param`, so prose such as `// @groups: see below` is not a directive.
    private static func directive(in line: String) -> (String, Substring)? {
        var text = Substring(line)
        func skipSpace(_ text: inout Substring) {
            while let first = text.first, first == " " || first == "\t" { text = text.dropFirst() }
        }
        skipSpace(&text)
        guard text.hasPrefix("//") else { return nil }
        text = text.dropFirst(2)
        skipSpace(&text)
        guard text.hasPrefix("@") else { return nil }
        text = text.dropFirst()
        let keyword = text.prefix { $0.isLetter }
        let rest = text.dropFirst(keyword.count)
        if let next = rest.first, next != " ", next != "\t", next != "\r" { return nil }
        return (String(keyword), rest)
    }

    private static func leadingInteger(_ text: inout Substring) -> Int? {
        while let first = text.first, first == " " || first == "\t" { text = text.dropFirst() }
        let digits = text.prefix { $0.isNumber }
        text = text.dropFirst(digits.count)
        return Int(digits)
    }

    private static func quoted(_ text: inout Substring) -> String? {
        while let first = text.first, first == " " || first == "\t" { text = text.dropFirst() }
        guard text.first == "\"" else { return nil }
        text = text.dropFirst()
        guard let end = text.firstIndex(of: "\"") else { return nil }
        let value = String(text[..<end])
        text = text[text.index(after: end)...]
        return value.trimmingCharacters(in: .whitespaces)
    }
}

extension EmbeddedFormula {
    /// How this effect's controls are laid out, read from its source.
    var controlLayout: EffectControlLayout {
        EffectControlLayout.parse(metalSource, params: params).layout
    }
}

// Here rather than in FormulaCatalog.swift: the Quick Look extensions compile
// that file without this one.
extension FormulaDescriptor {
    /// `layout`, read by the same parser as a custom formula's source.
    var controlLayout: EffectControlLayout? {
        layout.map { EffectControlLayout.parse($0.map { "// " + $0 }.joined(separator: "\n"), params: params).layout }
    }
}
