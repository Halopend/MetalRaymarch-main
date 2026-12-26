//
//  EffectKindGuide.swift
//  Threshold
//
//  The one description of what each kind of `.threshfx` is: what it does, when
//  it runs, where it shows up and what it displaces. The import sheet, Metal
//  Studio and Context/CUSTOM_SCENES.md all state these facts; keep them here
//  so they cannot drift apart.
//

import Foundation

extension EffectKind {
    /// Plain-English facts about one kind of effect.
    struct Guide: Equatable, Sendable {
        /// What the effect is, in one sentence.
        let summary: String
        /// When, and how often, the renderer calls it.
        let runs: String
        /// Where it shows up in the app.
        let location: String
        /// How many can be active, and what a new one displaces.
        let capacity: String
        /// What a change of its Metal source costs.
        let compile: String
        /// The function(s) its source must define, with `<Name>` for the stem.
        let functions: String
    }

    /// Fractals, space warps, surfaces and atmospheres are all part of the one
    /// scene shader, so a change to any of them rebuilds it.
    private static var sceneShaderCompileNote: String {
        String(localized: "Compiles into the scene shader. A change rebuilds it, which can take from a few seconds to tens of seconds.")
    }

    var guide: Guide {
        switch self {
        case .fractal:
            return Guide(
                summary: String(localized: "The shape itself: a distance estimator that tells the renderer how far any point is from the fractal."),
                runs: String(localized: "At every step of every ray, so it sets most of the cost of a frame."),
                location: String(localized: "Shape › Formula. An imported file is also saved as a scene in Explore › Custom Scenes."),
                capacity: String(localized: "One at a time. It becomes the scene's shape and shares its one slot with a space warp."),
                compile: Self.sceneShaderCompileNote,
                functions: "DE_<Name> + DE_<Name>_Dist"
            )
        case .spaceWarp:
            return Guide(
                summary: String(localized: "Bends the space the fractal sits in, whichever built-in fractal is showing."),
                runs: String(localized: "At every step of every ray, before the fractal's distance estimator."),
                location: String(localized: "It has no controls of its own. It stays with the scene, whichever built-in formula you pick, until you choose a custom fractal or open another scene."),
                capacity: String(localized: "One at a time. It shares its one slot with a custom fractal and replaces it, and the built-in Transform stack is bypassed while it is active."),
                compile: Self.sceneShaderCompileNote,
                functions: "customSpaceWarp + customSpaceWarpDEScale"
            )
        case .surface:
            return Guide(
                summary: String(localized: "Colours each point a ray hits, in place of the standard lighting."),
                runs: String(localized: "Once for each pixel that hits the fractal, after the ray has found the surface."),
                location: String(localized: "Style › Effects › Shaders › Surface Effects."),
                capacity: String(localized: "One at a time. A new one replaces the current surface effect and keeps the custom atmosphere."),
                compile: Self.sceneShaderCompileNote,
                functions: "Surface_<Name>"
            )
        case .atmosphere:
            return Guide(
                summary: String(localized: "Colours the air along each ray: haze, depth tint, glow."),
                runs: String(localized: "Once for every pixel, hit or miss, after fog and glow."),
                location: String(localized: "Style › Effects › Atmosphere."),
                capacity: String(localized: "Up to 8 in a row. A new one goes after the others and keeps the surface effect."),
                compile: Self.sceneShaderCompileNote,
                functions: "Atmosphere_<Name>"
            )
        case .filter:
            return Guide(
                summary: String(localized: "Changes the finished picture, like a photo filter. It sees pixels, not the fractal."),
                runs: String(localized: "Once for every pixel of the finished image, after upscaling."),
                location: String(localized: "Style › Post Processing, as a layer."),
                capacity: String(localized: "Filters stack: up to \(PostFilterLayer.maximumCount) layers, each reading the one above. A new one is added and replaces nothing."),
                compile: String(localized: "Compiles on its own in a moment. The scene shader is not rebuilt."),
                functions: "Filter_<Name>"
            )
        }
    }
}

// MARK: - What an import changes

/// The parts of the current scene and library an imported effect can displace.
/// A plain value so the import sheet's wording can be tested without an app.
struct EffectImportContext: Equatable, Sendable {
    /// What the library holds under the imported effect's id.
    enum LibraryMatch: Equatable, Sendable {
        case none
        /// The same id and the same Metal source.
        case identical
        /// The same id with different Metal source: importing overwrites it.
        case differentSource(name: String)
    }

    /// The custom fractal showing now, if any.
    var customFractalName: String?
    /// The custom space warp active now, if any.
    var spaceWarpName: String?
    /// The surface effect in use; nil is Standard shading.
    var surfaceName: String?
    /// The custom atmosphere in use, if any.
    var atmosphereName: String?
    /// The one of the scene's atmospheres this is another version of, if any.
    var replacedAtmosphereName: String?
    /// Post Processing layers in the scene.
    var filterLayerCount = 0
    var libraryMatch: LibraryMatch = .none
}

/// What importing an effect does right now, in the words the sheet shows.
struct EffectImportImpact: Equatable, Sendable {
    /// What the import replaces or adds in the current scene.
    let change: String
    /// Whether the scene changes. False when Post Processing is full: the
    /// filter is saved but no layer is added.
    let appliesToScene: Bool
    /// What happens in the library, when that is worth saying.
    let libraryNote: String?
    /// The import overwrites different code saved under the same id.
    let overwritesLibraryEntry: Bool

    init(kind: EffectKind, context: EffectImportContext,
         maximumFilterLayers: Int = PostFilterLayer.maximumCount) {
        var applies = true
        switch kind {
        case .fractal:
            // A fractal file opens as a whole scene built around it.
            if let name = context.customFractalName {
                change = String(localized: "Opens as a new scene with default settings, replacing the custom fractal “\(name)”.")
            } else if let name = context.spaceWarpName {
                change = String(localized: "Opens as a new scene with default settings, replacing the space warp “\(name)”, which uses the same slot.")
            } else {
                change = String(localized: "Opens as a new scene with default settings, replacing the scene on screen.")
            }
        case .spaceWarp:
            if let name = context.customFractalName {
                change = String(localized: "Replaces the custom fractal “\(name)”, which uses the same slot. The scene switches to Mandelbox, bent by this warp.")
            } else if let name = context.spaceWarpName {
                change = String(localized: "Replaces the space warp “\(name)”.")
            } else {
                change = String(localized: "Bends the fractal on screen. The built-in Transform stack is bypassed while the warp is active.")
            }
        case .surface:
            let kept = context.atmosphereName.map { String(localized: "The atmosphere “\($0)” stays.") }
                ?? String(localized: "Fog, glow and Post Processing stay as they are.")
            if let name = context.surfaceName {
                change = String(localized: "Replaces the current surface effect “\(name)”.") + " " + kept
            } else {
                change = String(localized: "Replaces Standard shading.") + " " + kept
            }
        case .atmosphere:
            if let name = context.replacedAtmosphereName {
                change = String(localized: "Replaces the current atmosphere “\(name)”. The surface effect stays.")
            } else {
                change = String(localized: "Adds an atmosphere after the scene's others. The surface effect stays.")
            }
        case .filter:
            if context.filterLayerCount < maximumFilterLayers {
                change = String(localized: "Adds layer \(context.filterLayerCount + 1) of \(maximumFilterLayers) at the bottom of Post Processing. Nothing is replaced.")
            } else {
                change = String(localized: "Post Processing is full (\(maximumFilterLayers) of \(maximumFilterLayers) layers). The filter is saved to your library but not added to this scene; remove a layer to use it.")
                applies = false
            }
        }
        appliesToScene = applies

        // Fractals are saved as scenes and space warps stay with the scene:
        // neither writes an effect file to the library on import.
        switch (kind, context.libraryMatch) {
        case (.fractal, _), (.spaceWarp, _):
            libraryNote = kind == .spaceWarp
                ? String(localized: "It is saved with the scene, not in your effects library.")
                : nil
            overwritesLibraryEntry = false
        case (_, .none):
            libraryNote = String(localized: "A copy is saved to your effects library.")
            overwritesLibraryEntry = false
        case (_, .identical):
            libraryNote = String(localized: "Your library already has this effect; nothing new is saved.")
            overwritesLibraryEntry = false
        case (_, .differentSource(let name)):
            libraryNote = String(localized: "Your library already has “\(name)” under the same id with different code. Importing overwrites it.")
            overwritesLibraryEntry = true
        }
    }
}
