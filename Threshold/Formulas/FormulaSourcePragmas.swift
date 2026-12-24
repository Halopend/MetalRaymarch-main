//
//  FormulaSourcePragmas.swift
//  Threshold
//
//  Parameter declarations parsed straight out of custom-formula Metal source,
//  so the live editor can regenerate the slider UI on every keystroke without
//  waiting for a compile. Pragmas are ordinary Metal line comments:
//
//      // @param 0 "Scale" default=2.0 min=0.5 max=4.0 step=0.01
//      // @param 3 "Julia Mode" default=0 min=0 max=1 bool
//
//  They survive round-trips inside `EmbeddedFormula.metalSource` unchanged,
//  are invisible to the Metal compiler and to older app versions, and are
//  serialized into the `.threshfx` `params` array on save so every existing
//  consumer (catalog registration, node batches, music targets, QuickLook)
//  works without schema changes.
//
//  Values NEVER flow through pragmas at render time — they declare UI only.
//  All parameter values ride the per-frame formulaParams[16] uniforms, so the
//  instant-parse UI and the debounced background compile can disagree for
//  seconds with zero rendering breakage (the SpaceWarpStackCodegen post-mortem
//  invariant).
//

import Foundation

/// One message anchored to a 1-based line of the user's formula source.
struct FormulaPragmaDiagnostic: Equatable, Sendable {
    enum Severity: Equatable, Sendable {
        case warning
        case error
    }

    var line: Int
    var severity: Severity
    var message: String
}

/// Result of scanning a formula source for `// @param` pragmas.
/// (Not Equatable: `FormulaParamDescriptor` deliberately has no synthesized
/// equality — see EmbeddedFormula's hand-written `==`.)
struct FormulaPragmaParseResult {
    /// Parsed declarations, sorted by index (deterministic ordinal so music
    /// bindings keyed by filtered position cannot silently re-point when the
    /// author reorders pragma lines).
    var params: [FormulaParamDescriptor]
    var diagnostics: [FormulaPragmaDiagnostic]
    /// True when at least one line attempted a `@param` pragma — the signal
    /// that pragmas (not a legacy JSON params array) are the source of truth.
    var hasPragmas: Bool
}

/// How `DE_<stem>` / `DE_<stem>_Dist` derivation went.
enum FormulaStemDerivation: Equatable {
    case derived(String)
    /// No stem defines both required functions.
    case missing
    /// More than one stem defines both; the author must disambiguate.
    case ambiguous([String])

    var stem: String? {
        if case .derived(let stem) = self { return stem }
        return nil
    }
}

enum FormulaPragmaParser {

    static let maxParamIndex = 15

    // MARK: - Parsing

    /// Scan `source` line by line for `// @param` pragmas. Malformed lines
    /// produce diagnostics, never crashes; well-formed params on other lines
    /// are unaffected.
    static func parse(_ source: String) -> FormulaPragmaParseResult {
        var params: [Int: FormulaParamDescriptor] = [:]
        var diagnostics: [FormulaPragmaDiagnostic] = []
        var hasPragmas = false
        var choices: [(line: Int, index: Int, choice: FormulaParamChoice)] = []

        let lines = source.components(separatedBy: "\n")
        for (offset, rawLine) in lines.enumerated() {
            let lineNumber = offset + 1
            if let body = directiveBody("@choice", of: rawLine) {
                if let (index, choice) = parseChoice(body) {
                    choices.append((lineNumber, index, choice))
                } else {
                    diagnostics.append(.init(line: lineNumber, severity: .warning, message: String(localized: "Expected a parameter index, a quoted label and a value, e.g. // @choice 0 \"Name\" value=1. This line is ignored.")))
                }
                continue
            }
            guard let body = directiveBody("@param", of: rawLine) else { continue }
            hasPragmas = true

            switch parsePragmaBody(body) {
            case .success(var descriptor, let warnings):
                for warning in warnings {
                    diagnostics.append(.init(line: lineNumber, severity: .warning, message: warning))
                }
                if params[descriptor.index] != nil {
                    diagnostics.append(.init(
                        line: lineNumber, severity: .error,
                        message: String(localized: "Duplicate @param index \(descriptor.index); this line is ignored.")))
                    continue
                }
                if descriptor.default < descriptor.min || descriptor.default > descriptor.max {
                    diagnostics.append(.init(
                        line: lineNumber, severity: .warning,
                        message: String(localized: "default=\(format(descriptor.default)) is outside min…max; clamped.")))
                    descriptor = FormulaParamDescriptor(
                        index: descriptor.index, name: descriptor.name,
                        default: Swift.min(Swift.max(descriptor.default, descriptor.min), descriptor.max),
                        min: descriptor.min, max: descriptor.max, step: descriptor.step,
                        isBool: descriptor.isBool, isHidden: descriptor.isHidden,
                        tripletGroup: descriptor.tripletGroup,
                        rangeGroup: descriptor.rangeGroup, rangeRole: descriptor.rangeRole)
                }
                params[descriptor.index] = descriptor
            case .failure(let message):
                diagnostics.append(.init(line: lineNumber, severity: .error, message: message))
            }
        }

        diagnostics += attach(choices, to: &params)

        return FormulaPragmaParseResult(
            params: params.values.sorted { $0.index < $1.index },
            diagnostics: diagnostics,
            hasPragmas: hasPragmas
        )
    }

    /// Gives each parameter the named values declared for it, in source order.
    /// What can't be used is skipped with a warning and leaves a slider: a
    /// source must read the same way in a build that knows no choices.
    private static func attach(_ choices: [(line: Int, index: Int, choice: FormulaParamChoice)],
                               to params: inout [Int: FormulaParamDescriptor]) -> [FormulaPragmaDiagnostic] {
        var diagnostics: [FormulaPragmaDiagnostic] = []
        var usable: [Int: [FormulaParamChoice]] = [:]
        for (line, index, choice) in choices {
            guard let param = params[index], param.isBool != true, param.isHidden != true,
                  (param.min...param.max).contains(choice.value),
                  !usable[index, default: []].contains(where: { $0.value == choice.value }) else {
                diagnostics.append(.init(line: line, severity: .warning, message: String(localized: "Choice “\(choice.label)” is ignored: @param \(index) must be a visible slider, and each value must be in its range and used once.")))
                continue
            }
            usable[index, default: []].append(choice)
        }
        for (index, list) in usable where list.count >= 2 { params[index]?.choices = list }
        return diagnostics
    }

    /// `<index> "Label" value=<number>`.
    private static func parseChoice(_ body: Substring) -> (Int, FormulaParamChoice)? {
        let pattern = #/\s*(\d+)\s+"((?:[^"\\]|\\.)+)"\s+value=(\S+)\s*/#
        guard let match = body.wholeMatch(of: pattern), let index = Int(match.1),
              let value = Float(match.3), value.isFinite else { return nil }
        let label = match.2.replacing(#/\\(.)/#) { String($0.1) }
        return (index, FormulaParamChoice(label: String(label), value: value))
    }

    /// Returns the text after `// @param` (or another `keyword`) when the line is a pragma attempt.
    /// The token match is WORD-BOUNDED: a prose line like `// @params: see
    /// below` shares the `@param` prefix but is not a pragma (the previous
    /// prefix match hard-failed it → `.blockedByParseIssues`, and on legacy
    /// payloads flipped `hasPragmas` → empty slider UI).
    private static func directiveBody(_ keyword: String, of line: String) -> Substring? {
        var trimmed = Substring(line)
        while let first = trimmed.first, first == " " || first == "\t" {
            trimmed = trimmed.dropFirst()
        }
        guard trimmed.hasPrefix("//") else { return nil }
        var comment = trimmed.dropFirst(2)
        while let first = comment.first, first == " " || first == "\t" {
            comment = comment.dropFirst()
        }
        guard comment.hasPrefix(keyword) else { return nil }
        let afterToken = comment.dropFirst(keyword.count)
        // Word boundary: `@param` must be followed by whitespace or EOL, so
        // `@params` / `@paramX` prose is not a pragma attempt.
        if let next = afterToken.first, next != " ", next != "\t" { return nil }
        return afterToken
    }

    private enum PragmaBodyResult {
        case success(FormulaParamDescriptor, warnings: [String])
        case failure(String)
    }

    private static func parsePragmaBody(_ body: Substring) -> PragmaBodyResult {
        var scanner = body[...]

        func skipWhitespace() {
            while let first = scanner.first, first == " " || first == "\t" {
                scanner = scanner.dropFirst()
            }
        }

        // <index>
        skipWhitespace()
        var indexText = ""
        while let first = scanner.first, first.isNumber {
            indexText.append(first)
            scanner = scanner.dropFirst()
        }
        guard let index = Int(indexText) else {
            return .failure(String(localized: "Expected a parameter index after @param, e.g. // @param 0 \"Name\" default=1 min=0 max=2"))
        }
        guard index >= 0, index <= maxParamIndex else {
            return .failure(String(localized: "Parameter index \(index) is out of range 0…\(maxParamIndex)."))
        }

        // "<Display Name>"
        skipWhitespace()
        guard scanner.first == "\"" else {
            return .failure(String(localized: "Expected a double-quoted display name after the index."))
        }
        scanner = scanner.dropFirst()
        var name = ""
        while let first = scanner.first {
            if first == "\\" {
                // Escaped character (the writer escapes \ and " in names).
                scanner = scanner.dropFirst()
                if let escaped = scanner.first {
                    name.append(escaped)
                    scanner = scanner.dropFirst()
                }
                continue
            }
            if first == "\"" { break }
            name.append(first)
            scanner = scanner.dropFirst()
        }
        guard scanner.first == "\"" else {
            return .failure(String(localized: "Unterminated display name — missing closing quote."))
        }
        scanner = scanner.dropFirst()
        guard !name.isEmpty else {
            return .failure(String(localized: "The display name must not be empty."))
        }

        // key=value pairs and flags, any order.
        var defaultValue: Float?
        var minValue: Float?
        var maxValue: Float?
        var stepValue: Float?
        var isBool = false
        var isHidden = false
        var tripletGroup: String?
        var rangeGroup: String?
        var rangeRole: FormulaRangeRole?
        var warnings: [String] = []

        while true {
            skipWhitespace()
            guard let first = scanner.first else { break }
            guard first.isLetter else {
                // Trailing PROSE after a well-formed pragma (e.g. a comment
                // like `— controls the fold`) is a warning, not a parse
                // error — only text that still looks like a pragma (a `=`
                // or an unterminated quote) stays a hard error.
                let rest = String(scanner)
                if !rest.contains("="), !rest.contains("\"") {
                    let trailing = String(rest.prefix(24))
                    warnings.append(String(localized: "Trailing text ignored: “\(trailing)”"))
                    break
                }
                return .failure(String(localized: "Unexpected text “\(String(scanner.prefix(12)))…” — expected key=value pairs or the bool/hidden flags."))
            }
            var token = ""
            while let ch = scanner.first, ch.isLetter || ch.isNumber || ch == "_" {
                token.append(ch)
                scanner = scanner.dropFirst()
            }
            if scanner.first == "=" {
                scanner = scanner.dropFirst()
                var valueText = ""
                while let ch = scanner.first, ch != " ", ch != "\t" {
                    valueText.append(ch)
                    scanner = scanner.dropFirst()
                }
                switch token {
                case "default", "min", "max", "step":
                    guard let value = Float(valueText), value.isFinite else {
                        return .failure(String(localized: "\(token)=\(valueText) is not a finite number."))
                    }
                    switch token {
                    case "default": defaultValue = value
                    case "min": minValue = value
                    case "max": maxValue = value
                    default: stepValue = value
                    }
                case "group":
                    // XYZ tie for single-finger gestures: three params with the
                    // same group move together.
                    let trimmed = valueText.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                    if trimmed.isEmpty {
                        warnings.append(String(localized: "group= needs a name; ignored."))
                    } else {
                        tripletGroup = trimmed
                    }
                case "rangeMin", "rangeMax":
                    // Min/max tie: the two ends edit together on one range bar.
                    let trimmed = valueText.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                    if trimmed.isEmpty {
                        warnings.append(String(localized: "\(token)= needs a name; ignored."))
                    } else {
                        rangeGroup = trimmed
                        rangeRole = token == "rangeMin" ? .lower : .upper
                    }
                default:
                    // Unknown keys warn and are skipped — their value need
                    // not be numeric (a future `curve=log` must not brick
                    // the whole pragma on older app versions).
                    warnings.append(String(localized: "Unknown key “\(token)” ignored."))
                }
            } else {
                switch token {
                case "bool": isBool = true
                case "hidden": isHidden = true
                default:
                    warnings.append(String(localized: "Unknown flag “\(token)” ignored."))
                }
            }
        }

        guard let defaultValue else { return .failure(String(localized: "Missing default=<value>.")) }
        guard let minValue else { return .failure(String(localized: "Missing min=<value>.")) }
        guard let maxValue else { return .failure(String(localized: "Missing max=<value>.")) }
        guard minValue < maxValue else {
            return .failure(String(localized: "min must be strictly less than max (got min=\(format(minValue)) max=\(format(maxValue)))."))
        }
        if let stepValue, stepValue <= 0 {
            return .failure(String(localized: "step must be positive."))
        }

        let descriptor = FormulaParamDescriptor(
            index: index,
            name: name,
            default: defaultValue,
            min: minValue,
            max: maxValue,
            step: stepValue ?? defaultStep(min: minValue, max: maxValue),
            isBool: isBool ? true : nil,
            isHidden: isHidden ? true : nil,
            tripletGroup: tripletGroup,
            rangeGroup: rangeGroup,
            rangeRole: rangeRole
        )
        return .success(descriptor, warnings: warnings)
    }

    /// ~200 increments across the range, snapped to a 1-2-5 series so the
    /// step reads as a human number (0.01, 0.02, 0.05, …).
    static func defaultStep(min: Float, max: Float) -> Float {
        let raw = (max - min) / 200
        guard raw > 0, raw.isFinite else { return 0.01 }
        let exponent = floor(log10(raw))
        let magnitude = pow(10, exponent)
        let mantissa = raw / magnitude
        let snapped: Float = mantissa < 1.5 ? 1 : (mantissa < 3.5 ? 2 : 5)
        return snapped * magnitude
    }

    // MARK: - Function stem derivation

    /// Derive the `functionStem` from the source: the unique `X` for which
    /// both `DE_X` and `DE_X_Dist` are defined. Removes a whole class of "stem
    /// doesn't match the functions" user error.
    static func deriveFunctionStem(from source: String, kind: EffectKind = .fractal) -> FormulaStemDerivation {
        // Match definitions, not calls into declared source modules. A portable
        // equation can call another DE pair without defining a second entry point.
        let nonCode = #"//[^\n]*|/\*[\s\S]*?\*/|"(?:\\.|[^"\\])*""#
        let code = source.replacingOccurrences(of: nonCode, with: " ", options: .regularExpression)
        let pattern = switch kind {
        case .surface: #"\bfloat3\s+Surface_([A-Za-z_][A-Za-z0-9_]*)\s*\([^;{}]*\)\s*\{"#
        case .filter: #"\bfloat3\s+Filter_([A-Za-z_][A-Za-z0-9_]*)\s*\([^;{}]*\)\s*\{"#
        case .atmosphere: #"\bfloat3\s+Atmosphere_([A-Za-z_][A-Za-z0-9_]*)\s*\([^;{}]*\)\s*\{"#
        default: #"\bfloat(?:2)?\s+DE_([A-Za-z_][A-Za-z0-9_]*)\s*\([^;{}]*\)\s*\{"#
        }
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return .missing }
        let tokens = Set(regex.matches(in: code, range: NSRange(code.startIndex..., in: code)).compactMap {
            Range($0.range(at: 1), in: code).map { String(code[$0]) }
        })

        let stems = tokens
            .filter { kind == .surface || kind == .filter || kind == .atmosphere || (!$0.hasSuffix("_Dist") && tokens.contains("\($0)_Dist")) }
            .sorted()
        switch stems.count {
        case 0: return .missing
        case 1: return .derived(stems[0])
        default: return .ambiguous(stems)
        }
    }

    // MARK: - Serialization

    /// Render a params array back into pragma lines — used to seed the editor
    /// when opening a legacy `.threshfx` whose params live only in JSON.
    static func pragmaLines(for params: [FormulaParamDescriptor]) -> String {
        params
            .sorted { $0.index < $1.index }
            .map { param in
                var line = "// @param \(param.index) \"\(Self.escape(param.name))\""
                line += " default=\(format(param.default))"
                line += " min=\(format(param.min))"
                line += " max=\(format(param.max))"
                line += " step=\(format(param.step))"
                if param.isBool == true { line += " bool" }
                if param.isHidden == true { line += " hidden" }
                if let group = param.tripletGroup, !group.isEmpty, !group.contains(" ") {
                    line += " group=\(group)"
                }
                if let group = param.rangeGroup, !group.isEmpty, !group.contains(" "), let role = param.rangeRole {
                    line += role == .lower ? " rangeMin=\(group)" : " rangeMax=\(group)"
                }
                for choice in param.choices ?? [] {
                    line += "\n// @choice \(param.index) \"\(Self.escape(choice.label))\" value=\(format(choice.value))"
                }
                return line
            }
            .joined(separator: "\n")
    }

    /// Escape `\` and `"` so a display name containing either survives the
    /// quoted round-trip (the parser mirrors this with its escape branch).
    private static func escape(_ name: String) -> String {
        name
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private static func format(_ value: Float) -> String {
        // Swift's Float description is the SHORTEST string that round-trips
        // the binary value — `%g` (6 significant digits) silently re-rounded
        // every pragma round-trip. The description form is locale-independent
        // ("." decimal point) and parses back via C's float scanner.
        String(describing: value)
    }
}
