import Foundation

// Turns scene files that carry Metal source into managed scenes.
//
// A managed scene (`.thresh`) stores references only; the formulas and effects
// it names ship with the app as `.threshfx` files or are built in. This tool
// does for a folder of scenes what a library save does for one, with the same
// code the app runs (`FractalPreset.resolved`, `storedForm`, the `.threshfx`
// container, the `@param` writer), plus one step a save never takes: a formula
// that nothing manages yet is written out as a formula file first.
//
// Built and run by Scripts/manage_bundled_scenes.sh. Usage:
//
//   manage-bundled-scenes [--dry-run] [--formulas DIR] [--embed ID]...
//                         [--params-record FILE] SCENES_DIR...
//
// For every `.thresh` (and legacy `.threshscene` / `.threshmp`) in each folder:
//   - each formula or effect the scene carries whose kind and id are managed
//     (built in, or a file in --formulas) is replaced by the managed version,
//     values following their control by name;
//   - one that nothing manages is written to --formulas as `<name>.threshfx`,
//     with its controls declared in the source as `// @param` lines when the
//     lines say exactly what the stored list says (otherwise the list stays
//     beside the source), and is managed from then on;
//   - the scene is rewritten holding references only. Only those objects
//     change: every other field of the file stays as it was written.
// An id given with --embed stays inside its scene, and so does everything in
// a scene the user chose to embed: that file is renamed `.threshx` and not a
// byte of it changes. A `.threshx` file is never touched: the extension is the
// record that a scene keeps its own formula, so a second run changes nothing.
//
// --params-record writes the control list each extracted formula had beside
// its code, for the test that proves the sliders did not change.

@main
struct ManageBundledScenes {
    static let sceneExtensions: Set<String> = ["thresh", "threshscene", "threshmp"]

    struct Scene {
        let url: URL
        var preset: FractalPreset
        let bytes: Int
    }

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("error: \(message)\n".utf8))
        exit(1)
    }

    static func typeFolder(of kind: EffectKind) -> String {
        switch kind {
        case .fractal: "DE"
        case .spaceWarp: "Space Warp"
        case .surface: "Surface"
        case .atmosphere: "Atmosphere"
        case .filter: "Filter"
        }
    }

    static func sameParams(_ a: [FormulaParamDescriptor], _ b: [FormulaParamDescriptor]) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let sort = { (list: [FormulaParamDescriptor]) in list.sorted { $0.index < $1.index } }
        return (try? encoder.encode(sort(a))) == (try? encoder.encode(sort(b)))
    }

    /// `formula` as a file holds it: controls declared in the source when
    /// that loses nothing.
    static func declaringControls(_ formula: EmbeddedFormula) -> (formula: EmbeddedFormula, inSource: Bool) {
        let declared = FormulaPragmaParser.parse(formula.metalSource)
        if declared.hasPragmas { return (formula, sameParams(declared.params, formula.params)) }
        guard !formula.params.isEmpty else { return (formula, true) }
        var candidate = formula
        candidate.metalSource = FormulaPragmaParser.pragmaLines(for: formula.params) + "\n" + formula.metalSource
        let parsed = FormulaPragmaParser.parse(candidate.metalSource)
        guard parsed.hasPragmas, sameParams(parsed.params, formula.params) else { return (formula, false) }
        return (candidate, true)
    }

    /// `value` with every formula or effect object that carries Metal source
    /// replaced by what `replacement` holds at the same place.
    static func swappingSources(in value: Any, for replacement: Any?) -> Any? {
        if let object = value as? [String: Any] {
            if object["metalSource"] != nil {
                guard let reference = replacement as? [String: Any], reference["metalSource"] == nil,
                      reference["id"] as? String == object["id"] as? String else { return nil }
                return reference
            }
            let other = replacement as? [String: Any]
            var result: [String: Any] = [:]
            for (key, child) in object {
                guard let swapped = swappingSources(in: child, for: other?[key]) else { return nil }
                result[key] = swapped
            }
            return result
        }
        if let list = value as? [Any] {
            let other = replacement as? [Any]
            var result: [Any] = []
            for (index, child) in list.enumerated() {
                let match = other.flatMap { $0.indices.contains(index) ? $0[index] : nil }
                guard let swapped = swappingSources(in: child, for: match) else { return nil }
                result.append(swapped)
            }
            return result
        }
        return value
    }

    /// The scene's file with its formula and effect objects replaced by the
    /// references `stored` holds, and nothing else in it touched: a field
    /// this build no longer reads, or would write differently, stays as the
    /// file had it. The result must read back as `stored` itself.
    static func referencing(_ scene: Scene, as stored: FractalPreset,
                            encoder: JSONEncoder, decoder: JSONDecoder) -> Data? {
        guard let original = try? SceneFileCodec.jsonData(from: Data(contentsOf: scene.url)),
              let document = try? JSONSerialization.jsonObject(with: original),
              let model = try? JSONSerialization.jsonObject(with: encoder.encode(stored)) as? [String: Any],
              var swapped = swappingSources(in: document, for: model) as? [String: Any] else { return nil }
        swapped["schemaVersion"] = stored.schemaVersion
        guard let json = try? JSONSerialization.data(withJSONObject: swapped, options: [.sortedKeys, .withoutEscapingSlashes]),
              var reread = try? decoder.decode(FractalPreset.self, from: json) else { return nil }
        reread.fileIsSelfContained = stored.fileIsSelfContained
        guard (try? encoder.encode(reread)) == (try? encoder.encode(stored)) else {
            FileHandle.standardError.write(Data("“\(scene.preset.name)”: the file with only its sources swapped does not read back as the stored scene\n".utf8))
            return nil
        }
        return try? SceneFileCodec.compressJSON(json)
    }

    static func main() {
        var dryRun = false
        var formulasPath = "Threshold/Examples/Formulas"
        var embedIDs: Set<String> = []
        var paramsRecord: String?
        var folders: [String] = []
        var arguments = Array(CommandLine.arguments.dropFirst())
        while !arguments.isEmpty {
            let argument = arguments.removeFirst()
            func value() -> String {
                guard !arguments.isEmpty else { fail("\(argument) needs a value") }
                return arguments.removeFirst()
            }
            switch argument {
            case "--dry-run": dryRun = true
            case "--formulas": formulasPath = value()
            case "--embed": embedIDs.insert(value())
            case "--params-record": paramsRecord = value()
            default: folders.append(argument)
            }
        }
        guard !folders.isEmpty else {
            fail("usage: manage-bundled-scenes [--dry-run] [--formulas DIR] [--embed ID]... [--params-record FILE] SCENES_DIR...")
        }
        let formulasDirectory = URL(fileURLWithPath: formulasPath, isDirectory: true)
        let fm = FileManager.default
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys

        var scenes: [Scene] = []
        for folder in folders {
            let directory = URL(fileURLWithPath: folder, isDirectory: true)
            let names = ((try? fm.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
            for name in names where sceneExtensions.contains((name as NSString).pathExtension.lowercased()) {
                let url = directory.appendingPathComponent(name)
                guard let data = try? Data(contentsOf: url),
                      var preset = try? SceneFileCodec.decode(FractalPreset.self, from: data, decoder: decoder) else {
                    fail("\(url.path) does not decode")
                }
                preset.fileIsSelfContained = false
                scenes.append(Scene(url: url, preset: preset, bytes: data.count))
            }
        }

        var managed = EffectCatalog.builtIns + BundledFormulaLibrary.load(from: formulasDirectory)
        var catalog = EffectCatalog(managed)

        // What nothing manages yet, by kind and id, with every scene's copy.
        var carried: [String: [(scene: String, formula: EmbeddedFormula)]] = [:]
        var order: [String] = []
        for scene in scenes {
            for item in scene.preset.slots where !item.isUnresolved
                && catalog.managed(item.effectKind, id: item.id) == nil && !embedIDs.contains(item.id) {
                let key = "\(item.effectKind.rawValue)|\(item.id)"
                if carried[key] == nil { order.append(key) }
                carried[key, default: []].append((scene.preset.name, item))
            }
        }

        var record: [String: [FormulaParamDescriptor]] = [:]
        var formulaBytes = 0
        for key in order {
            let copies = carried[key]!
            // The copy from the scene named after the formula, where there is
            // one: that scene is the formula's own example.
            let chosen = (copies.first { $0.scene == $0.formula.name } ?? copies[0]).formula
            for copy in copies where !copy.formula.isSameCode(as: chosen) {
                fail("“\(copy.scene)” carries other code under \(key) than the copy chosen for the formula file. Pass --embed \(chosen.id) to keep that formula inside its scenes, or give the variant an id of its own.")
            }
            let (formula, inSource) = declaringControls(chosen)
            guard let data = try? EmbeddedFormulaContainer(formula: formula).encode() else {
                fail("\(key) does not validate as a formula file")
            }
            let invalid = CharacterSet(charactersIn: "/\\?%*|\"<>:\n\r")
            let stem = formula.name.components(separatedBy: invalid).joined()
            // One folder per type, as the shipped files are sorted.
            let folder = formulasDirectory.appendingPathComponent(typeFolder(of: formula.effectKind), isDirectory: true)
            let url = folder.appendingPathComponent("\(stem).threshfx")
            if fm.fileExists(atPath: url.path) { fail("\(url.path) already exists and holds another id") }
            // The file must read back as the same controls the scenes had.
            guard let reread = try? JSONDecoder().decode(EmbeddedFormulaContainer.self, from: data).formula,
                  sameParams(reread.params, chosen.params) else {
                fail("\(key): the formula file would not read back with the controls its scenes carry")
            }
            record[key] = chosen.params
            formulaBytes += data.count
            print("formula  \(url.lastPathComponent)  \(data.count) bytes  \(chosen.params.count) controls \(inSource ? "declared in the source" : "kept beside the source")  used by \(copies.map(\.scene).joined(separator: ", "))")
            if !dryRun {
                try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
                do { try data.write(to: url, options: .atomic) } catch { fail("\(url.path): \(error.localizedDescription)") }
            }
            managed.append(reread)
        }
        catalog = EffectCatalog(managed)

        var before = 0
        var after = 0
        var changed = 0
        for scene in scenes {
            before += scene.bytes
            let hadMetal = scene.preset.carriesMetal
            let keepsOwn = scene.preset.embedsEffects
                || scene.preset.slots.contains { !$0.isUnresolved && embedIDs.contains($0.id) }
            if keepsOwn {
                // Its own copies, exactly as they are: the file moves to the
                // extension that says so and not a byte of it changes.
                let target = scene.url.deletingPathExtension().appendingPathExtension("threshx")
                after += scene.bytes
                changed += 1
                print("embedded  \(target.lastPathComponent)  \(scene.bytes) bytes, renamed only")
                if !dryRun {
                    do { try fm.moveItem(at: scene.url, to: target) } catch { fail("\(target.path): \(error.localizedDescription)") }
                }
                continue
            }
            // Say so when a scene's own copy is not what is managed under
            // its id: the scene takes the managed version, as it would on
            // opening, and that is worth a look at the picture.
            for item in scene.preset.slots where !item.isUnresolved {
                if let found = catalog.managed(item.effectKind, id: item.id), !found.isSameCode(as: item) {
                    print("note      “\(scene.preset.name)” carried other code for \(item.effectKind.rawValue) \(item.id) than the managed version it now follows")
                }
            }
            let resolution = scene.preset.resolved(in: catalog)
            guard resolution.missing.isEmpty else {
                fail("“\(scene.preset.name)” references \(resolution.missing.map(\.id).joined(separator: ", ")), which nothing manages")
            }
            var stored = resolution.scene.storedForm(in: catalog)
            // Written by a build that knows references.
            stored.schemaVersion = FractalPreset.currentSchemaVersion
            guard !stored.carriesMetal else {
                let names = stored.unmanagedItems(in: catalog).map(\.id).joined(separator: ", ")
                fail("“\(scene.preset.name)” would still carry \(names)")
            }
            let legacyName = scene.url.pathExtension.lowercased() != "thresh"
            guard hadMetal || legacyName else { after += scene.bytes; continue }
            guard let data = referencing(scene, as: stored, encoder: encoder, decoder: decoder) else {
                fail("“\(scene.preset.name)” does not encode")
            }
            let target = scene.url.deletingPathExtension().appendingPathExtension("thresh")
            after += data.count
            changed += 1
            print("managed   \(target.lastPathComponent)  \(scene.bytes) -> \(data.count) bytes")
            guard !dryRun else { continue }
            do {
                try data.write(to: target, options: .atomic)
                if target != scene.url { try fm.removeItem(at: scene.url) }
            } catch { fail("\(target.path): \(error.localizedDescription)") }
        }

        if let paramsRecord, !dryRun, !record.isEmpty {
            let url = URL(fileURLWithPath: paramsRecord)
            var all = (try? JSONDecoder().decode([String: [FormulaParamDescriptor]].self, from: Data(contentsOf: url))) ?? [:]
            all.merge(record) { _, new in new }
            let recorder = JSONEncoder()
            recorder.outputFormatting = [.prettyPrinted, .sortedKeys]
            do { try recorder.encode(all).write(to: url, options: .atomic) }
            catch { fail("\(url.path): \(error.localizedDescription)") }
        }
        print("\(scenes.count) scenes read, \(changed) rewritten\(dryRun ? " (dry run, nothing written)" : ""): \(before) -> \(after) bytes; \(order.count) formula files added, \(formulaBytes) bytes")
    }
}
