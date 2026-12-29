import Foundation
import simd

/// A line of math that is shown with its letters, shown again with the numbers of now, and worked out. All three come from the
/// same text, so what a card says is what it computes.
indirect enum StepMath {
    enum Value: Equatable {
        case number(Double), list([Double])
        var numbers: [Double] { switch self { case .number(let x): [x]; case .list(let v): v } }
        init(_ v: SIMD3<Double>) { self = .list([v.x, v.y, v.z]) }
    }
    case number(Double), name(String), minus(StepMath), tuple([StepMath]), call(String, [StepMath]), pair(Character, StepMath, StepMath)

    // MARK: Reading

    init(_ text: String) {
        var words: [String] = [], rest = Substring(text)
        while let c = rest.first {
            let isWord: (Character) -> Bool = { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "'" || $0 == "₀" }
            let word: Substring = c.isNumber ? rest.prefix { $0.isNumber || $0 == "." } : isWord(c) ? rest.prefix(while: isWord) : rest.prefix(1)
            if c != " " { words.append(String(word)) }
            rest = rest.dropFirst(word.count)
        }
        var at = 0
        func isNext(_ s: String) -> Bool { at < words.count && words[at] == s }
        func list() -> [StepMath] { var all = [sum()]; while isNext(",") { at += 1; all.append(sum()) }; at += 1; return all }
        func atom() -> StepMath {
            guard at < words.count else { return .number(.nan) }
            let word = words[at]; at += 1
            if word == "(" { let all = list(); return all.count > 1 ? .tuple(all) : all[0] }
            if word == "-" { return .minus(power()) }
            if let x = Double(word) { return .number(x) }
            if isNext("(") { at += 1; return .call(word, list()) }
            return .name(word)
        }
        func power() -> StepMath { let a = atom(); guard isNext("^") else { return a }; at += 1; return .pair("^", a, atom()) }
        func product() -> StepMath { var a = power(); while isNext("*") || isNext("/") { let o = Character(words[at]); at += 1; a = .pair(o, a, power()) }; return a }
        func sum() -> StepMath { var a = product(); while isNext("+") || isNext("-") { let o = Character(words[at]); at += 1; a = .pair(o, a, product()) }; return a }
        self = sum()
    }

    // MARK: Working out

    /// Nil while something in it is not known.
    func value(_ known: [String: Value]) -> Value? {
        switch self {
        case .number(let x): return .number(x)
        case .name(let n): return known[n]
        case .minus(let a): return a.value(known).map { Self.each([$0]) { -$0[0] } }
        case .tuple(let all):
            let v = all.compactMap { $0.value(known) }; return v.count == all.count ? .list(v.flatMap(\.numbers)) : nil
        case .pair(let o, let a, let b):
            guard let x = a.value(known), let y = b.value(known) else { return nil }
            return Self.each([x, y]) { v in
                switch o { case "+": v[0] + v[1]; case "-": v[0] - v[1]; case "*": v[0] * v[1]; case "/": v[0] / v[1]; default: pow(v[0], v[1]) }
            }
        case .call(let f, let all):
            let v = all.compactMap { $0.value(known) }; guard v.count == all.count, let first = v.first else { return nil }
            switch f {
            case "len": return .number(first.numbers.reduce(0) { $0 + $1 * $1 }.squareRoot())
            case "sort": return .list(first.numbers.sorted(by: >))
            case "max": return v.count == 1 ? .number(first.numbers.max() ?? 0) : Self.each(v) { $0.max() ?? 0 }
            case "min": return v.count == 1 ? .number(first.numbers.min() ?? 0) : Self.each(v) { $0.min() ?? 0 }
            case "abs": return Self.each(v) { abs($0[0]) }
            case "floor": return Self.each(v) { $0[0].rounded(.down) }
            case "round": return Self.each(v) { $0[0].rounded() }
            case "dot": return v.count == 2 ? .number(zip(v[0].numbers, v[1].numbers).reduce(0) { $0 + $1.0 * $1.1 }) : nil
            case "clamp": return Self.each(v) { min(max($0[0], $0[1]), $0[2]) }
            case "sqrt": return Self.each(v) { $0[0].squareRoot() }
            case "ln": return Self.each(v) { log($0[0]) }
            case "sin": return Self.each(v) { sin($0[0]) }
            case "cos": return Self.each(v) { cos($0[0]) }
            case "asin": return Self.each(v) { asin(min(max($0[0], -1), 1)) }
            case "acos": return Self.each(v) { acos(min(max($0[0], -1), 1)) }
            case "angle": return Self.each(v) { atan2($0[1], $0[0]) }
            case "when": return Self.each(v) { $0[0] < $0[1] ? $0[2] : $0[3] }
            default: return nil
            }
        }
    }
    /// Number by number, where a single number goes with every one of a list.
    private static func each(_ v: [Value], _ f: ([Double]) -> Double) -> Value {
        let n = v.compactMap { if case .list(let l) = $0 { l.count } else { nil } }.min()
        guard let n else { return .number(f(v.map { $0.numbers[0] })) }
        return .list((0..<n).map { i in f(v.map { if case .list(let l) = $0 { l[i] } else { $0.numbers[0] } }) })
    }

    // MARK: Writing

    /// Raised text is between ⟨ and ⟩. What belongs to the point starts with `point`, and a number of the scene with `scene`. Both end with `plain`.
    static let point = "\u{E000}", scene = "\u{E001}", plain = "\u{E002}"
    static func unmarked(_ s: String) -> String { s.filter { !"\(point)\(scene)\(plain)".contains($0) } }
    private static func marked(_ s: String, _ name: String) -> String { (name.count > 2 ? scene : point) + s + plain }
    static func written(_ v: Value) -> String { if case .list(let l) = v { "(\(l.map(written).joined(separator: ", ")))" } else { written(v.numbers[0]) } }
    static func written(_ x: Double) -> String {
        guard x.isFinite else { return "∞" }
        let a = abs(x); if a < 1e-9 { return "0" }
        func fixed(_ y: Double, _ places: Int) -> String { y.formatted(.number.precision(.fractionLength(0...places)).grouping(.never).sign(strategy: .never)) }
        let sign = x < 0 ? "−" : ""
        if a >= 1e4 || a < 0.001 { let e = Int(log10(a).rounded(.down)); return "\(sign)\(fixed(a / pow(10, Double(e)), 1))×10⟨\(e < 0 ? "−" : "")\(abs(e))⟩" }
        return sign + fixed(a, a >= 100 ? 0 : a >= 10 ? 1 : a >= 0.1 ? 2 : 4)
    }

    private var rank: Int { switch self { case .pair(let o, _, _): o == "+" || o == "-" ? 1 : o == "^" ? 3 : 2; case .minus: 2; default: 9 } }
    /// The line with its letters, or with the value in place of every letter that has one in `known`.
    func text(_ known: [String: Value] = [:]) -> String {
        func wrap(_ x: StepMath, _ least: Int) -> String {
            let s = x.text(known), isNegative = Self.unmarked(s).hasPrefix("−") || s.contains("⟨")
            if x.rank < least { return "(\(s))" }
            if case .name(let n) = x, known[n] != nil, isNegative, least > 1 { return "(\(s))" }
            return s
        }
        switch self {
        case .number(let x): return Self.written(x)
        case .name(let n): return Self.marked(known[n].map(Self.written) ?? Self.shown(n), n)
        case .minus(let a): return "−" + wrap(a, 3)
        case .tuple(let all): return "(\(all.map { $0.text(known) }.joined(separator: ", ")))"
        case .pair("^", let a, let b): return "\(wrap(a, 4))⟨\(b.text(known))⟩"
        case .pair(let o, let a, let b):
            let least = o == "/" ? 3 : o == "+" ? 1 : 2
            var second = wrap(b, least); if Self.unmarked(second).hasPrefix("−") { second = "(\(second))" }
            return wrap(a, rank) + (o == "*" ? " · " : o == "-" ? " − " : " \(o) ") + second
        case .call(let f, let all):
            let t = all.map { $0.text(known) }
            switch f {
            case "abs", "len": return "|\(t[0])|"
            case "sqrt": return "√(\(t[0]))"
            case "when": return String(localized: "\(t[2]) if \(t[0]) < \(t[1]), otherwise \(t[3])")
            case "sort": return String(localized: "largest first \(t[0])")
            case "angle": return String(localized: "angle(\(t.joined(separator: ", ")))")
            default: return "\(f)(\(t.joined(separator: ", ")))"
            }
        }
    }
    /// A letter stays as it is. A word is the name of a control, in the person's language.
    static func shown(_ name: String) -> String { name.count > 2 ? name.replacingOccurrences(of: "_", with: " ").localizedDisplay : name.replacingOccurrences(of: "'", with: "′") }
}

/// The lines of one step's card, and what they start from.
struct StepSums {
    /// One of the scene's own numbers, by the name of its control. `_` stands for a space.
    struct Known { let label: String, value: StepMath.Value
        init(_ label: String, _ value: Double) { self.label = label; self.value = .number(value) }
        init(_ label: String, _ value: [Double]) { self.label = label; self.value = .list(value) }
    }
    struct Line: Identifiable { let id: Int, name: String, letters: String, numbers: String, value: String, amount: StepMath.Value? }
    var numbers: [Known] = []
    /// What is known of the point besides where it is.
    var also: [String: StepMath.Value] = [:]
    var rows: [(String, String)]
    var note: String?

    /// Every line with its value, each knowing those before it.
    func lines(_ z: SteppedFormula.Point) -> [Line] {
        var known = Dictionary(numbers.map { ($0.label, $0.value) }) { $1 }
        known.merge(["p": .init(z.place), "x": .number(z.q.x), "y": .number(z.q.y), "z": .number(z.q.z), "w": .number(z.w), "p₀": .init(z.from), "n": .number(z.near),
                     "q": .list([z.q.x, z.q.y, z.q.z, z.q.w]), "a": .number(z.q.x), "v": .list([z.q.y, z.q.z, z.q.w])]) { $1 }
        known.merge(also) { $1 }
        return rows.enumerated().map { i, row in
            let math = StepMath(row.1), value = math.value(known), numbers = math.text(known); known[row.0] = value
            return Line(id: i, name: StepMath.shown(row.0), letters: math.text(), numbers: numbers, value: value.map(StepMath.written) ?? "", amount: value)
        }
    }
}
