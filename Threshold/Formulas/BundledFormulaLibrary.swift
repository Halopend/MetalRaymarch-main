import Foundation

/// The formula files that ship with the app (`Examples/Formulas/<type>/*.threshfx`,
/// one folder per kind of effect; the folder is for people, the file says its kind):
/// distance estimators and effects the bundled scenes name, managed by the
/// app like its built-in effects. Scenes reference them by kind and id.
enum BundledFormulaLibrary {
    /// Set to a folder of `.threshfx` files to read them from there instead
    /// of the bundle, for tools that run outside an app bundle.
    static let directoryEnvironmentKey = "THRESHOLD_BUNDLED_FORMULAS"

    /// Where an extension keeps them: its build copies the folder in whole.
    static let extensionSubdirectory = "Formulas/Formulas"

    /// Read once: a few small files, so the launch restore can use them.
    /// The app's own build copies the files flat beside its other resources,
    /// thousands of them, so only that one level is looked at: this runs
    /// during launch. An extension keeps the folders.
    static let shared: [EmbeddedFormula] = {
        if let path = ProcessInfo.processInfo.environment[directoryEnvironmentKey], !path.isEmpty {
            return load(from: URL(fileURLWithPath: path, isDirectory: true))
        }
        let flat = load(Bundle.main.urls(forResourcesWithExtension: "threshfx", subdirectory: nil) ?? [])
        guard flat.isEmpty else { return flat }
        return load(from: Bundle.main.resourceURL?.appendingPathComponent(extensionSubdirectory, isDirectory: true))
    }()

    /// Every `.threshfx` under `directory`, for a folder of formula files
    /// outside a bundle (the source tree, a tool).
    static func load(from directory: URL?) -> [EmbeddedFormula] {
        guard let directory,
              let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil,
                                                              options: [.skipsHiddenFiles]) else { return [] }
        return load(enumerator.compactMap { $0 as? URL }.filter { $0.pathExtension.lowercased() == "threshfx" })
    }

    /// The formulas in `files`, in file-name order, one per kind and id. A
    /// file that does not decode or validate is skipped.
    static func load(_ files: [URL]) -> [EmbeddedFormula] {
        let urls = files
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        var seen = Set<String>()
        var formulas: [EmbeddedFormula] = []
        for url in urls {
            guard let formula = (try? EmbeddedFormulaContainer.decode(fromContainerAt: url))?.formula,
                  seen.insert("\(formula.effectKind.rawValue)|\(formula.id)").inserted else { continue }
            formulas.append(formula)
        }
        return formulas
    }
}
