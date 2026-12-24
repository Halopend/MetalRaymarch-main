//
//  ThresholdError.swift
//  Threshold
//
//  Unified error domain for the entire application.
//  Subsystem-specific errors are nested enums to keep a flat import.
//

import Foundation

/// Top-level error type for the Threshold application.
/// Each case wraps a subsystem-specific error for easy pattern-matching.
enum ThresholdError: Error, Equatable, CustomStringConvertible {
    case rendering(RenderingError)
    case pipeline(PipelineError)
    case music(MusicError)
    case preset(PresetError)
    case animation(AnimationError)

    // MARK: - Rendering

    enum RenderingError: Error, Equatable, CustomStringConvertible {
        case metalLibraryUnavailable
        case commandQueueCreationFailed
        case uniformBufferCreationFailed
        case depthStencilCreationFailed
        case meshBuildFailed(String)
        case frameEncodingFailed(String)

        var description: String {
            switch self {
            case .metalLibraryUnavailable:       return String(localized: "Metal shader library unavailable")
            case .commandQueueCreationFailed:     return String(localized: "Failed to create Metal command queue")
            case .uniformBufferCreationFailed:    return String(localized: "Failed to create uniform buffer")
            case .depthStencilCreationFailed:     return String(localized: "Failed to create depth stencil state")
            case .meshBuildFailed(let msg):       return String(localized: "Mesh build failed: \(msg)")
            case .frameEncodingFailed(let msg):   return String(localized: "Frame encoding failed: \(msg)")
            }
        }
    }

    // MARK: - Pipeline

    enum PipelineError: Error, Equatable, CustomStringConvertible {
        case compilationFailed(key: String, detail: String)
        case computeCompilationFailed(key: String, detail: String)
        case cacheEviction(count: Int)

        var description: String {
            switch self {
            case .compilationFailed(let key, let detail):
                return String(localized: "Pipeline compilation failed [\(key)]: \(detail)")
            case .computeCompilationFailed(let key, let detail):
                return String(localized: "Compute pipeline failed [\(key)]: \(detail)")
            case .cacheEviction(let count):
                return String(localized: "Evicted \(count) stale pipeline(s) from cache")
            }
        }
    }

    // MARK: - Music

    enum MusicError: Error, Equatable, CustomStringConvertible {
        case authFailed(service: String, reason: String)
        case tokenRefreshFailed(service: String)
        case playbackFailed(service: String, reason: String)
        case libraryLoadFailed(service: String, reason: String)
        case microphoneAccessDenied
        case audioEngineStartFailed(String)
        case noServiceConnected

        var description: String {
            switch self {
            case .authFailed(let svc, let reason):
                return String(localized: "\(svc) auth failed: \(reason)")
            case .tokenRefreshFailed(let svc):
                return String(localized: "\(svc) token refresh failed — please re-authenticate")
            case .playbackFailed(let svc, let reason):
                return String(localized: "\(svc) playback failed: \(reason)")
            case .libraryLoadFailed(let svc, let reason):
                return String(localized: "\(svc) library load failed: \(reason)")
            case .microphoneAccessDenied:
                return String(localized: "Microphone access denied. Enable in Settings.")
            case .audioEngineStartFailed(let detail):
                return String(localized: "Audio engine start failed: \(detail)")
            case .noServiceConnected:
                return String(localized: "No music service connected")
            }
        }
    }

    // MARK: - Preset

    enum PresetError: Error, Equatable, CustomStringConvertible {
        case saveFailed(String)
        case loadFailed(String)
        case importFailed(String)
        case exportFailed(String)
        case backupFailed(String)
        case corruptedData(String)
        /// The scene opened, but names formulas or effects (given by name)
        /// that this device does not have.
        case missingContent([String])
        /// The named scene cannot be exported: it names formulas or effects
        /// (given by name) that this device does not have.
        case exportMissingContent(scene: String, missing: [String])

        var description: String {
            switch self {
            case .missingContent(let names): return MissingContentWording.opened(names)
            case .exportMissingContent(let scene, let names): return MissingContentWording.export(scene: scene, names)
            case .saveFailed(let msg):      return String(localized: "Preset save failed: \(msg)")
            case .loadFailed(let msg):      return String(localized: "Preset load failed: \(msg)")
            case .importFailed(let msg):    return String(localized: "Preset import failed: \(msg)")
            case .exportFailed(let msg):    return String(localized: "Preset export failed: \(msg)")
            case .backupFailed(let msg):    return String(localized: "Backup failed: \(msg)")
            case .corruptedData(let msg):   return String(localized: "Corrupted preset data: \(msg)")
            }
        }
    }

    // MARK: - Animation

    enum AnimationError: Error, Equatable, CustomStringConvertible {
        case saveFailed(String)
        case loadFailed(String)
        case importFailed(String)
        case exportFailed(String)

        var description: String {
            switch self {
            case .saveFailed(let msg):   return String(localized: "Animation save failed: \(msg)")
            case .loadFailed(let msg):   return String(localized: "Animation load failed: \(msg)")
            case .importFailed(let msg): return String(localized: "Animation import failed: \(msg)")
            case .exportFailed(let msg): return String(localized: "Animation export failed: \(msg)")
            }
        }
    }

    // MARK: - Severity

    /// How urgently the error should be surfaced to the user.
    enum Severity {
        case info       // Transient, auto-dismiss in 3s
        case warning    // Auto-dismiss in 5s
        case critical   // Persists until dismissed
    }

    var severity: Severity {
        switch self {
        case .rendering:                              return .critical
        case .pipeline(.compilationFailed):           return .warning
        case .pipeline(.computeCompilationFailed):    return .warning
        case .pipeline(.cacheEviction):               return .info
        case .music(.authFailed):                     return .warning
        case .music(.tokenRefreshFailed):             return .warning
        case .music(.microphoneAccessDenied):         return .warning
        case .music(.audioEngineStartFailed):         return .warning
        case .music(.playbackFailed):                 return .info
        case .music(.libraryLoadFailed):              return .info
        case .music(.noServiceConnected):             return .info
        case .preset(.corruptedData):                 return .critical
        case .preset:                                 return .warning
        case .animation:                              return .warning
        }
    }

    /// User-facing message (shorter than `description` for UI display).
    var userMessage: String {
        switch self {
        case .rendering(let e):      return e.description
        case .pipeline(let e):       return e.description
        case .music(let e):          return e.description
        case .preset(let e):         return e.description
        case .animation(let e):      return e.description
        }
    }

    var description: String { userMessage }
}
