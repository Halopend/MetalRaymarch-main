// Writes the source of every program that the Verified Engine needs for the app's own formulas and scenes, one file each, named
// after the SHA-256 of what is in it. Compiled together with the engine by precompile_engine_shaders.sh, which compiles the files.
// EngineShadersTests checks that these are the programs the app asks for.
import CryptoKit
import Foundation

@main enum PrecompileEngineShaders {
    static func main() throws {
        let root = URL(filePath: CommandLine.arguments[1]), out = URL(filePath: CommandLine.arguments[2])
        func files(_ folder: String, _ kinds: String...) throws -> [URL] {
            try FileManager.default.contentsOfDirectory(at: root.appending(path: folder), includingPropertiesForKeys: nil).filter { kinds.contains($0.pathExtension) }.sorted { $0.path < $1.path }
        }
        // Those the app brings. A scene may bring one of its own.
        let own = try ["Mandelbox", "Mandelbulb", "Menger Sponge", "Quaternion Julia", "Octahedron", "Menger Sphere", "Theli Pseudo Kleinian", "Kleinian"].map { try FormulaFile(contentsOf: root.appending(path: "Engine/Formulas/\($0).threshfx")) }
        let formulas = try own + files("Threshold/Examples/Formulas/DE", "threshfx").map { try FormulaFile(contentsOf: $0, helpers: own) }
        let atmospheres = try files("Engine/Formulas/Atmospheres", "threshfx").map { try AtmosphereFile(contentsOf: $0) }
        let surfaces = try (files("Engine/Formulas/Surfaces", "threshfx") + files("Threshold/Examples/Formulas/Surface", "threshfx")).map { try SurfaceFile(contentsOf: $0) }
        let fog = atmospheres.first { $0.id == SceneFile.fogID }!.atmosphere(), glow = atmospheres.first { $0.id == SceneFile.glowID }!.atmosphere()
        let cel = surfaces.first { $0.name == "Cel Shading" }!.surface()
        var sources = Set<String>()
        // Vision Pro draws with Upscaling unless it is switched off, and then traces edges, see EngineTrial.choose.
        var edges = Renderer.Options(); edges.adaptiveSampling = true; edges.sharesQueue = true; edges.overlaps = true
        let options = CommandLine.arguments.contains("upscaled") ? [Renderer.Options(), edges] : [Renderer.Options()]
        /// As the app draws every scene: with a clearing, a palette and the fog, whether they show or not.
        func add(_ scene: Scene) {
            var scene = scene; scene.clearing = Clearing(radius: 1)
            if scene.palette == nil { scene.palette = Palette() }
            if scene.atmospheres.first?.function != fog.function { scene.atmospheres.insert(fog, at: 0) }
            for o in options { sources.formUnion(Renderer.sources(for: scene, options: o)) }
        }
        /// By itself, without and with a glow: the two programs it has before anything else changes its shape.
        func add(_ formula: Formula) {
            var scene = Scene(nodes: [Node(.formula(formula))])
            add(scene); scene.atmospheres = [fog, glow]; add(scene)
        }
        func add(_ formula: FormulaFile) { add(formula.formula()) }
        for formula in formulas { add(formula) }
        // The Mandelbulb for Zoom to Surface: its usual settings in both forms, and any others.
        let bulbs = ([[:], [5: 1], [0: 7]] as [[Int: Float]]).map { Formula.mandelbulb($0) }
        for bulb in bulbs { add(bulb) }
        // The look is a program of its own, the same for every shape: each surface with each atmosphere, for one that is picked in any scene.
        let more = atmospheres.filter { $0.id != SceneFile.fogID && $0.id != SceneFile.glowID }.map { [$0.atmosphere()] }
        for surface in [nil] + surfaces.map({ Optional($0.surface()) }) {
            for air in [[]] + more {
                for halo in [[], [glow]] {
                    var scene = Scene(nodes: [Node(.solid(Solid(.cube)))]); scene.palette = Palette(); scene.surface = surface; scene.atmospheres = [fog] + halo + air
                    for o in options { sources.insert(Renderer.sources(for: scene, options: o)[2]) }
                }
            }
        }
        let named = SceneFile.formulas(formulas)
        for url in try files("Threshold/Examples/Scenes", "thresh", "threshx") + files("Threshold/Examples/Mixed", "thresh") + files("Threshold/Examples/Music Presets", "thresh") {
            // What the engine's own reader leaves to the app.
            var saved = try JSONSerialization.jsonObject(with: SceneFile.unpacked(Data(contentsOf: url))) as? [String: Any] ?? [:], known = named
            if saved["fractalType"] as? String == "mandelboxSphereProjection" { saved["fractalType"] = "mandelbox" }
            if let brought = saved["embeddedFormula"] as? [String: Any], let name = brought["name"] as? String, brought["metalSource"] ?? brought["source"] != nil {
                let formula = try FormulaFile(data: JSONSerialization.data(withJSONObject: ["threshfx": 2, "effect": brought]), helpers: own)
                known[name] = formula; add(formula)
            }
            // A scene the engine cannot draw has no program.
            guard let file = try? SceneFile(data: JSONSerialization.data(withJSONObject: saved), formulas: known, atmospheres: atmospheres, surfaces: surfaces) else { continue }
            var scene = file.scene; if saved["boundingShapeEnabled"] as? Bool ?? (saved["mixedModeScene"] as? Bool == true) { scene.bounds = Bounds(radius: 1) }
            if scene.surface == nil, saved["cellShadingEnabled"] as? Bool == true { scene.surface = cel }
            for more in (saved["surfaceEffect"] as? [String: Any])?["moreAtmospheres"] as? [[String: Any]] ?? [] {
                guard let id = (more["effect"] as? [String: Any])?["id"] as? String, let file = atmospheres.first(where: { $0.id == id }) else { continue }
                scene.atmospheres.append(file.atmosphere())
            }
            add(scene)
            if saved["fractalType"] as? String == "mandelbulb", scene.nodes.count == 1, scene.nodes[0].transforms.isEmpty { for bulb in bulbs { var near = scene; near.nodes[0].content = .formula(bulb); add(near) } }
            // Vision Pro draws a Kaleidoscope as mirrors.
            if String(decoding: try JSONSerialization.data(withJSONObject: saved), as: UTF8.self).contains("threshold.filter.kaleidoscope") {
                scene.mirrors = Mirrors(centre: .zero, axis: SIMD3(0, 0, 1), start: SIMD3(1, 0, 0), count: 6); add(scene)
            }
        }
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        for source in sources {
            let name = SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
            try Data(source.utf8).write(to: out.appending(path: name + ".metal"))
        }
    }
}
