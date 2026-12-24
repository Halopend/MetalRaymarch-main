import SwiftUI

struct SurfaceEffectsControls: View {
    let appModel: AppModel
    @State private var isCompiling = false
    @State private var errorMessage: String?
    @State private var importRequest: EmbeddedFormula?
    @State private var selectionTask: Task<Void, Never>?

    private var config: SurfaceEffectConfig {
        let display = appModel.controlStateStore.display
        return display.surfaceEffect ?? (display.lightingMode == .simple ? .simple(ambient: display.simpleAmbientFill) : .standard)
    }

    var body: some View {
        let choices = self.choices
        let current = self.current(in: choices)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Surface Effects", systemImage: "lightbulb.2").font(.headline)
                Spacer(minLength: 8)
                effectActions
            }
            // One tap per surface: the list is short, so every choice stays
            // in view; a long library scrolls sideways.
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(choices) { choice in
                        EffectChip(name: choice.name, icon: choice.icon, isSelected: choice == current,
                                   sceneContent: choice.sceneContent,
                                   onImport: { importRequest = choice.sceneContent },
                                   action: { choose(choice) })
                    }
                }
                .padding(.vertical, 1)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Surface Effect")
            .disabled(isCompiling)
            Text(current.summary(effect: config.effect))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Label(current.appliesNote, systemImage: "info.circle")
                .font(.caption2).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            MissingContentNotice(missing: appModel.missingContentShown.filter { $0.kind == .surface || $0.kind == .atmosphere })
            if let effect = config.effect { EffectUpdateNotice(appModel: appModel, effect: effect) }
            SurfaceEffectParameters(appModel: appModel)
            if isCompiling { ProgressView("Compiling surface effect…").font(.caption) }
            if let errorMessage { Text(errorMessage).font(.caption).foregroundStyle(.red) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .moduleCard(.blue)
        .importsSceneContent($importRequest)
        .onDisappear { selectionTask?.cancel() }
    }

    private var effectActions: some View {
        EffectActionsMenu(appModel: appModel, kind: .surface, current: config.effect, makeDraft: {
            var effect = BundledSurfaceEffects.simple
            effect.id = "user.surface.\(UUID().uuidString.lowercased())"
            effect.name = String(localized: "New Surface Effect")
            return effect
        }, onError: { errorMessage = $0 })
        .disabled(isCompiling)
    }

    // MARK: Choices

    struct Choice: Identifiable, Hashable {
        enum Kind { case standard, simple, library(EmbeddedFormula), openScene(EmbeddedFormula) }
        let kind: Kind
        var id: String {
            switch kind {
            case .standard: "standard"
            case .simple: "simple"
            case .library(let effect): "library.\(effect.id)"
            case .openScene: "openScene"
            }
        }
        var name: String {
            switch kind {
            case .standard: String(localized: "Standard")
            case .simple: String(localized: "Simple")
            case .library(let effect), .openScene(let effect): effect.name.localizedDisplay
            }
        }
        /// The effect, when only the open scene has it.
        var sceneContent: EmbeddedFormula? {
            if case .openScene(let effect) = kind { effect } else { nil }
        }
        var icon: String {
            switch kind {
            case .standard: "lightbulb.2"
            case .simple: "sun.min"
            case .library: "function"
            case .openScene: "link"
            }
        }
        func summary(effect: EmbeddedFormula?) -> String {
            switch kind {
            case .standard:
                String(localized: "Scene colours with spotlight, sunlight, shadows, ambient occlusion and specular highlights.")
            case .simple, .library, .openScene:
                effect?.formulaDescription?.localizedDisplay
                    ?? String(localized: "Surface shading defined by this effect, with its own controls and optional scene colours.")
            }
        }
        /// Which other controls this surface listens to.
        var appliesNote: String {
            switch kind {
            case .standard:
                String(localized: "Light Animation moves its spotlight. Lighting › Softness, Cell Shading and Ambient Occlusion apply.")
            case .simple:
                String(localized: "Its light is fixed: Light Animation and Lighting's shading controls don't apply. Fog, glow and grading still do.")
            case .library, .openScene:
                String(localized: "It reads the spotlight Light Animation moves, but not Lighting's shading controls. Fog, glow and grading still apply.")
            }
        }
        static func == (lhs: Choice, rhs: Choice) -> Bool { lhs.id == rhs.id }
        func hash(into hasher: inout Hasher) { hasher.combine(id) }
    }

    private var choices: [Choice] {
        // Everything managed: built-in effects first, then those shipped as
        // formula files, then the library's. One row per id.
        let effects = appModel.effectCatalog.all(of: .surface).filter { $0.id != BundledSurfaceEffects.simple.id }
        return [Choice(kind: .standard), Choice(kind: .simple)]
            + effects.map { Choice(kind: .library($0)) }
            + [appModel.openSceneContent(of: .surface)].compactMap { $0 }.map { Choice(kind: .openScene($0)) }
    }

    private func current(in choices: [Choice]) -> Choice {
        guard let effect = config.effect else { return Choice(kind: .standard) }
        if let own = choices.first(where: { $0.sceneContent?.isSameCode(as: effect) == true }) { return own }
        // The managed one with this code, under whatever id.
        if let managed = appModel.effectCatalog.equivalent(of: effect), managed.id != BundledSurfaceEffects.simple.id {
            return Choice(kind: .library(managed))
        }
        return effect.id == BundledSurfaceEffects.simple.id ? Choice(kind: .simple) : Choice(kind: .library(effect))
    }

    private func choose(_ choice: Choice) {
        switch choice.kind {
        case .standard: select(.standard)
        case .simple: select(.simple())
        case .library(let effect), .openScene(let effect): select(SurfaceEffectConfig(effect: effect, useSceneColors: true))
        }
    }

    private func select(_ choice: SurfaceEffectConfig) {
        // A surface choice replaces the surface only: the custom atmosphere
        // shown beside it belongs to the same config and stays.
        var next = choice
        // The slot, so the name of an atmosphere this device is missing
        // stays with the scene too.
        next.atmosphereSlot = config.atmosphereSlot
        next.atmosphereValues = config.atmosphereValues
        next.fullStepGlow = config.fullStepGlow
        selectionTask?.cancel()
        selectionTask = Task { @MainActor in
            isCompiling = true
            errorMessage = nil
            defer { isCompiling = false }
            switch await appModel.selectSurfaceEffect(next) {
            case .ready: break
            case .invalid(let error), .compileFailed(let error):
                if !Task.isCancelled { errorMessage = error.localizedDescription }
            default: errorMessage = String(localized: "Open the renderer to apply this effect.")
            }
        }
    }
}

/// Shares the same independent parameter controls with Metal Studio.
struct SurfaceEffectParameters: View {
    let appModel: AppModel
    private var config: SurfaceEffectConfig {
        let display = appModel.controlStateStore.display
        return display.surfaceEffect ?? (display.lightingMode == .simple ? .simple(ambient: display.simpleAmbientFill) : .standard)
    }
    var body: some View {
        if let effect = config.effect {
            if let presets = effect.presets, !presets.isEmpty {
                let current = config.currentPreset
                Text("Presets").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(presets) { preset in
                            Button { update { $0.apply(preset) } } label: {
                                Text(preset.name.localizedDisplay)
                                    .font(.subheadline)
                                    .lineLimit(1)
                                    .padding(.horizontal, 10).padding(.vertical, 6)
                                    .frame(minHeight: 32)
                                    .background(Capsule().fill(preset == current ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.12)))
                                    .overlay(Capsule().strokeBorder(preset == current ? Color.accentColor : .clear, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(preset == current ? .isSelected : [])
                        }
                    }
                    .padding(.vertical, 1)
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Presets")
            }
            HStack(spacing: 8) {
                Button { appModel.requestShaderBake() } label: { Label("Bake", systemImage: "oven") }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Compiles the current values into the shader now, instead of waiting for them to hold still.")
                ShaderBakeStatusLabel(appModel: appModel)
                Spacer(minLength: 0)
            }
            // A colour group can carry this switch beside its swatch instead.
            if !effect.controlLayout.placesSceneColors {
                Toggle("Use Scene Colors", isOn: Binding(get: { config.useSceneColors }, set: { value in
                    update { $0.useSceneColors = value }
                }))
                Text("Uses the palette and Mapping Mode from Coloring. Turn off to let the effect supply its own colors.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            EffectControlLayoutView(effect: effect, value: surfaceParameterBinding, rangeKey: { parameter in
                effect.id == BundledSurfaceEffects.simple.id ? nil : "surface.\(effect.id).\(parameter.index)"
            }, sceneColors: Binding(get: { config.useSceneColors }, set: { value in update { $0.useSceneColors = value } })) { parameter in
                if parameter.isBool == true {
                    Toggle(parameter.name.localizedDisplay, isOn: Binding(get: { config.value(at: parameter.index) >= 0.5 }, set: { value in
                        update { $0.setValue(value ? 1 : 0, at: parameter.index) }
                    }))
                } else if parameter.min < parameter.max {
                    let step = parameter.step >= 1 && parameter.step.rounded() == parameter.step ? parameter.step : nil
                    let key = step == nil && effect.id != BundledSurfaceEffects.simple.id ? "surface.\(effect.id).\(parameter.index)" : nil
                    VStack(alignment: .leading) {
                        HStack {
                            Text(parameter.name.localizedDisplay)
                            Spacer()
                            ParameterValueField(surfaceParameterBinding(parameter.index),
                                                in: parameter.min...parameter.max, step: step,
                                                rangeKey: key, allowsExtendedValues: key != nil)
                                .monospacedDigit()
                        }.font(.caption)
                        ParameterSlider(value: surfaceParameterBinding(parameter.index),
                                        in: parameter.min...parameter.max, step: step,
                                        rangeKey: key, showsValue: false, allowsRangeOverride: key != nil)
                    }
                }
            }
        }
    }
    private func surfaceParameterBinding(_ index: Int) -> Binding<Float> {
        Binding(get: { config.value(at: index) }, set: { value in
            update { $0.setValue(value, at: index) }
        })
    }
    private func update(_ change: (inout SurfaceEffectConfig) -> Void) {
        var next = config
        change(&next)
        appModel.renderSettings.surfaceEffect = next
        appModel.controlStateStore.display.surfaceEffect = next
    }
}
