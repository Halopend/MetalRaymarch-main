//
//  StorageLocation.swift
//  Threshold
//
//  Single source of truth for WHERE the user's presets, scenes, and animations
//  live. The user picks a storage mode — local (sandboxed) or iCloud Drive — and
//  every store folder resolves off the active root. The chosen folder IS the
//  source of truth: the managers load from it, watch it live, and mirror
//  add/remove. A separate local Backups folder is an always-on safety net,
//  independent of the mode.
//
//      <root>/
//        ├── Scenes/            (.thresh; legacy .threshscene / .threshmp)
//        ├── Music Presets/     (legacy folder, scanned for scenes)
//        └── Animations/        (.threshanim; legacy .threshanimv)
//
//  Local root  : App sandbox  Documents/Threshold/
//  iCloud root : the ubiquity container's Documents/ (browseable in Files.app)
//
//  Backups     : App sandbox  Documents/Backups/   (never synced, auto-managed)
//
//  A Mac build without the sandbox uses Application Support/Threshold Unsigned
//  Builds/Documents/ in place of Documents/.
//

import Foundation
import Observation

enum StorageMode: String, Codable, CaseIterable, Sendable {
    case local
    case iCloud

    var displayName: String {
        switch self {
        case .local:  return String(localized: "On This Device")
        case .iCloud: return String(localized: "iCloud Drive")
        }
    }

    var iconName: String {
        switch self {
        case .local:  return "internaldrive"
        case .iCloud: return "icloud"
        }
    }
}

@Observable
@MainActor
final class StorageLocation {

    /// Shared instance — managers and UI all resolve the active root through this.
    static let shared = StorageLocation()

    // MARK: - Subfolder names (mirror the app's internal Examples layout)

    nonisolated static let scenesSubdir       = "Scenes"
    nonisolated static let musicPresetsSubdir = "Music Presets"
    nonisolated static let animationsSubdir   = "Animations"
    nonisolated static let settingsSubdir     = "Settings"
    nonisolated static let formulasSubdir     = "Formulas"

    nonisolated static let allStoreSubdirs = [scenesSubdir, musicPresetsSubdir, animationsSubdir, settingsSubdir, formulasSubdir]

    // MARK: - Notifications

    /// Posted after the active mode changes (object = the new StorageMode.rawValue).
    nonisolated static let modeChangedNotification = Notification.Name("StorageLocation.modeChanged")
    /// Posted when the active root first becomes usable (object = the root URL).
    /// For iCloud this fires after async container discovery completes.
    nonisolated static let rootResolvedNotification = Notification.Name("StorageLocation.rootResolved")

    // MARK: - State

    private nonisolated static let modeKey = "Storage.mode"
    private nonisolated static let hasChosenKey = "Storage.hasChosenMode"

    private(set) var mode: StorageMode
    /// Whether the user has made an explicit first-run storage choice yet.
    /// Drives the one-time choice prompt at launch.
    private(set) var hasChosenMode: Bool = UserDefaults.standard.bool(forKey: hasChosenKey)
    /// Resolved iCloud store root (nil until the container is discovered / when unavailable).
    private(set) var iCloudRoot: URL?
    private(set) var isICloudAvailable = false

    init() {
        let raw = UserDefaults.standard.string(forKey: Self.modeKey)
        self.mode = raw.flatMap(StorageMode.init(rawValue:)) ?? .local
        ensureLayout(at: localRoot)
        ensureBackupsRoot()
        if mode == .iCloud, Self.testHostRoot == nil { resolveICloud() }
    }

    // MARK: - Roots

    /// The Documents folder the app keeps its own files in. A Mac build without
    /// the sandbox, such as an unsigned one made for a check, would otherwise
    /// see the person's real Documents folder and fill it with copies of scenes.
    nonisolated static let documentsRoot: URL = {
        #if os(macOS)
        if ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] == nil {
            return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Threshold Unsigned Builds/Documents", isDirectory: true)
        }
        #endif
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }()

    /// Local (sandboxed) store root: Documents/Threshold/.
    var localRoot: URL {
        if let testHostRoot = Self.testHostRoot { return testHostRoot }
        return Self.documentsRoot.appendingPathComponent("Threshold", isDirectory: true)
    }

    #if DEBUG || THRESHOLD_TESTING
    /// Test-only override for the active store root. When set, `activeRoot` returns
    /// it regardless of mode so tests can exercise the real folder-mirroring against
    /// a temp directory instead of the app sandbox. Never compiled into Release.
    var testRootOverride: URL?

    /// Store root of a process that hosts tests. An unsigned test host sees the
    /// same Documents and Application Support folders as the person's own
    /// library, so it gets a temporary folder and never opens theirs.
    nonisolated static let testHostRoot: URL? = {
        let process = ProcessInfo.processInfo
        guard process.environment["XCTestConfigurationFilePath"] != nil
                || process.environment["THRESHOLD_HEADLESS_TEST_HOST"] == "1" else { return nil }
        let temporary = FileManager.default.temporaryDirectory
        removeFinishedTestHosts(in: temporary)
        return temporary
            .appendingPathComponent("\(testHostPrefix)\(process.processIdentifier)", isDirectory: true)
    }()

    private nonisolated static let testHostPrefix = "ThresholdTestHost-"

    /// Every test host copies the shipped scenes into its folder. A host can
    /// end without a chance to clean up, so the next one removes the folders
    /// of processes that no longer run.
    nonisolated static func removeFinishedTestHosts(in folder: URL) {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix(testHostPrefix) {
            guard let id = pid_t(name.dropFirst(testHostPrefix.count)), id > 0,
                  kill(id, 0) != 0, errno == ESRCH else { continue }
            try? fm.removeItem(at: folder.appendingPathComponent(name))
        }
    }
    #else
    nonisolated static let testHostRoot: URL? = nil
    #endif

    /// The active store root for the current mode. `nil` when iCloud is chosen but
    /// its container has not resolved yet — callers should fall back or wait for
    /// `rootResolvedNotification`.
    var activeRoot: URL? {
        #if DEBUG || THRESHOLD_TESTING
        if let testRootOverride { return testRootOverride }
        #endif
        if let testHostRoot = Self.testHostRoot { return testHostRoot }
        switch mode {
        case .local:  return localRoot
        case .iCloud: return iCloudRoot
        }
    }

    /// Always-local Backups root (never synced). A safety net independent of mode.
    var backupsRoot: URL {
        if let testHostRoot = Self.testHostRoot {
            return testHostRoot.appendingPathComponent("Backups", isDirectory: true)
        }
        return Self.documentsRoot.appendingPathComponent("Backups", isDirectory: true)
    }

    /// Whether `url` is a file inside the currently selected library root.
    /// Opening one of these files should load it in place rather than offering
    /// to import a second copy into the folder that already owns it.
    func containsInActiveStore(_ url: URL) -> Bool {
        guard let activeRoot else { return false }
        return Self.contains(url, in: activeRoot)
    }

    /// Canonical component-based containment used by open-file routing. Resolving
    /// symlinks prevents a link under the store root from making an outside file
    /// look managed, while path components avoid `/Threshold Copy` matching
    /// `/Threshold` by string prefix alone.
    nonisolated static func contains(_ url: URL, in root: URL) -> Bool {
        guard url.isFileURL, root.isFileURL else { return false }

        let candidate = url.standardizedFileURL.resolvingSymlinksInPath()
        let canonicalRoot = root.standardizedFileURL.resolvingSymlinksInPath()
        let candidateComponents = candidate.pathComponents
        let rootComponents = canonicalRoot.pathComponents

        guard candidateComponents.count > rootComponents.count else { return false }
        return candidateComponents.prefix(rootComponents.count).elementsEqual(rootComponents)
    }

    // MARK: - Subfolder accessors (relative to a given root)

    nonisolated static func scenesDir(_ root: URL) -> URL { root.appendingPathComponent(scenesSubdir, isDirectory: true) }
    nonisolated static func musicPresetsDir(_ root: URL) -> URL { root.appendingPathComponent(musicPresetsSubdir, isDirectory: true) }
    nonisolated static func animationsDir(_ root: URL) -> URL { root.appendingPathComponent(animationsSubdir, isDirectory: true) }
    nonisolated static func formulasDir(_ root: URL) -> URL { root.appendingPathComponent(formulasSubdir, isDirectory: true) }

    // MARK: - Mode selection

    /// Switch the active storage mode and persist it. Resolves the iCloud
    /// container if needed and notifies observers so the managers can re-point.
    /// Migration/merge between stores is handled by the caller (AppModel) so the
    /// data move can take a pre-switch Backups snapshot first.
    /// Record that the user made an explicit storage choice (even if they kept the
    /// default), so the first-run prompt doesn't reappear.
    func markModeChosen() {
        guard !hasChosenMode else { return }
        hasChosenMode = true
        UserDefaults.standard.set(true, forKey: Self.hasChosenKey)
    }

    func setMode(_ newMode: StorageMode) {
        markModeChosen()
        guard newMode != mode else { return }
        mode = newMode
        UserDefaults.standard.set(newMode.rawValue, forKey: Self.modeKey)
        if newMode == .iCloud {
            resolveICloud()
        } else {
            ensureLayout(at: localRoot)
        }
        NotificationCenter.default.post(name: Self.modeChangedNotification, object: newMode.rawValue)
        if let root = activeRoot {
            NotificationCenter.default.post(name: Self.rootResolvedNotification, object: root)
        }
    }

    // MARK: - Layout

    /// Create the store subfolders under `root` if missing (idempotent).
    func ensureLayout(at root: URL) {
        Self.ensureStoreLayout(at: root)
    }

    nonisolated static func ensureStoreLayout(at root: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        for sub in Self.allStoreSubdirs {
            try? fm.createDirectory(at: root.appendingPathComponent(sub, isDirectory: true),
                                    withIntermediateDirectories: true)
        }
    }

    private func ensureBackupsRoot() {
        try? FileManager.default.createDirectory(at: backupsRoot, withIntermediateDirectories: true)
    }

    // MARK: - iCloud resolution

    /// Discovers the ubiquity container off the main actor and caches the root.
    /// Safe to call repeatedly. Posts `rootResolvedNotification` on first success.
    func resolveICloud() {
        Task {
            let root = await Self.discoverICloudRoot()
            if let root {
                let firstResolve = self.iCloudRoot == nil
                self.iCloudRoot = root
                self.isICloudAvailable = true
                self.ensureLayout(at: root)
                if firstResolve, self.mode == .iCloud {
                    NotificationCenter.default.post(name: Self.rootResolvedNotification, object: root)
                }
            } else {
                self.iCloudRoot = nil
                self.isICloudAvailable = false
            }
        }
    }

    private nonisolated static func discoverICloudRoot() async -> URL? {
        guard let containerURL = FileManager.default.url(forUbiquityContainerIdentifier: nil) else {
            return nil
        }
        // NSUbiquitousContainerIsDocumentScopePublic surfaces Documents/ in
        // Files.app; the container is named via NSUbiquitousContainerName, so
        // Documents/ IS the Threshold root (no extra path component).
        let docs = containerURL.appendingPathComponent("Documents", isDirectory: true)
        try? FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        return docs
    }
}
