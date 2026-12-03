//
//  AppLog.swift
//  Threshold
//
//  Unified-logging replacement for ad-hoc print() diagnostics. Messages reach
//  Console.app and `log stream` on device builds (print() output is lost when
//  untethered) and carry a per-file category.
//

import os

enum AppLog {
    private static let subsystem = "com.puppypower.Threshold"
    private static let loggers = OSAllocatedUnfairLock<[String: Logger]>(initialState: [:])

    private static func logger(for fileID: String) -> Logger {
        // "Threshold/PresetManager.swift" -> "PresetManager"
        let file = fileID.split(separator: "/").last.map(String.init) ?? fileID
        let category = file.hasSuffix(".swift") ? String(file.dropLast(6)) : file
        return loggers.withLock { cache in
            if let existing = cache[category] { return existing }
            let created = Logger(subsystem: subsystem, category: category)
            cache[category] = created
            return created
        }
    }

    /// Routine diagnostics (startup facts, scan summaries).
    static func info(_ message: String, fileID: String = #fileID) {
        logger(for: fileID).info("\(message, privacy: .public)")
    }

    /// Failures and degraded states worth keeping in the persisted log.
    static func error(_ message: String, fileID: String = #fileID) {
        logger(for: fileID).error("\(message, privacy: .public)")
    }
}
