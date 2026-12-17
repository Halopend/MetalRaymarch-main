//
//  LocaleFormat.swift
//  Threshold
//
//  Region-aware text for numbers, units, durations and joined sequences.
//  Everything here follows `Locale.current`, so Foundation's CLDR data picks
//  the decimal mark, digit grouping, unit abbreviations and spacing: a reader
//  in Montréal sees "2,5 m" and "16,7 ms", a reader in Toronto "2.5 m".
//
//  App targets only (the Quick Look extensions list their sources one by one
//  and do not include this file).
//

import Foundation

enum LocaleFormat {
    // MARK: Units

    /// A length authored in metres. Kept in metres in every region: room and
    /// platform sizes are authored and compared in metres.
    static func length(meters: Double, fractionDigits: Int = 1) -> String {
        Measurement(value: meters, unit: UnitLength.meters)
            .formatted(.measurement(width: .abbreviated, usage: .asProvided,
                                    numberFormatStyle: .number.precision(.fractionLength(fractionDigits))))
    }

    /// A frame or GPU time ("16.7 ms").
    static func milliseconds(_ value: Double, fractionDigits: Int = 1) -> String {
        Measurement(value: value, unit: UnitDuration.milliseconds)
            .formatted(.measurement(width: .abbreviated, usage: .asProvided,
                                    numberFormatStyle: .number.precision(.fractionLength(fractionDigits))))
    }

    // MARK: Durations

    /// A short duration in seconds with a fixed number of decimals ("1.5s",
    /// "1,5 s").
    static func seconds(_ value: Double, fractionDigits: Int = 1) -> String {
        guard value.isFinite else { return "—" }
        return Duration.seconds(value).formatted(
            .units(allowed: [.seconds], width: .narrow,
                   fractionalPart: .show(length: fractionDigits)))
    }

    /// Seconds under a minute ("12.3s"), minutes and seconds above ("2m 5s").
    static func compactDuration(_ value: Double) -> String {
        guard value.isFinite else { return "—" }
        if value < 60 { return seconds(value) }
        return Duration.seconds(value.rounded(.down)).formatted(
            .units(allowed: [.minutes, .seconds], width: .narrow))
    }

    /// A playback clock ("1:05").
    static func clock(seconds value: Double) -> String {
        guard value.isFinite, value > 0 else {
            return Duration.zero.formatted(.time(pattern: .minuteSecond))
        }
        return Duration.seconds(Int64(value)).formatted(.time(pattern: .minuteSecond))
    }

    // MARK: Sequences

    /// True when the app is running in a right-to-left localization.
    static var isRightToLeft: Bool {
        let identifier = Bundle.main.preferredLocalizations.first ?? Locale.current.identifier
        return Locale.Language(identifier: identifier).characterDirection == .rightToLeft
    }

    /// Joins steps of a sequence with an arrow that points the way the reader
    /// reads. "→" is not mirrored by the bidirectional algorithm, unlike "›".
    static var sequenceSeparator: String { isRightToLeft ? " ← " : " → " }
}
