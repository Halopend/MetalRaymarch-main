import SwiftUI

/// The sliders of one custom Post Processing layer: its Amount and every
/// parameter its filter declares. Shared by the layer's card and Metal Studio,
/// so both edit the same layer.
struct CustomFilterParameters: View {
    let cache: ControlStateStore
    let layerID: UUID

    private var settings: CustomFilterSettings? {
        cache.lighting.filterLayers.first { $0.id == layerID }?.custom
    }

    var body: some View {
        if let settings {
            EffectSliderRow(
                icon: "circle.lefthalf.filled", label: "Amount",
                value: Binding(get: { self.settings?.amount ?? 0 },
                               set: { value in stage { $0.amount = value } }),
                range: 0...1, enabled: .constant(true),
                onChanged: { cache.commitFilterLayers() },
                showToggle: false, allowsRangeOverride: false
            )
            EffectControlLayoutView(effect: settings.effect, value: { index in
                Binding(get: { self.settings?.value(at: index) ?? 0 },
                        set: { value in
                            stage { $0.setValue(value, at: index) }
                            cache.commitFilterLayers()
                        })
            }) { parameter in
                if parameter.isBool == true {
                    Toggle(parameter.name.localizedDisplay, isOn: Binding(
                        get: { (self.settings?.value(at: parameter.index) ?? 0) >= 0.5 },
                        set: { on in
                            stage { $0.setValue(on ? 1 : 0, at: parameter.index) }
                            cache.commitFilterLayers()
                        }))
                        .font(.subheadline)
                } else if parameter.min < parameter.max {
                    EffectSliderRow(
                        icon: "slider.horizontal.3", label: parameter.name.localizedDisplay,
                        value: Binding(
                            get: { self.settings?.value(at: parameter.index) ?? parameter.default },
                            set: { value in stage { $0.setValue(value, at: parameter.index) } }),
                        range: parameter.min...parameter.max, enabled: .constant(true),
                        onChanged: { cache.commitFilterLayers() },
                        showToggle: false, allowsRangeOverride: false,
                        step: parameter.step >= 1 && parameter.step.rounded() == parameter.step ? parameter.step : nil
                    )
                }
            }
        }
    }

    /// Changes the layer without sending it to the renderer (a slider
    /// mid-drag); `commitFilterLayers` sends it.
    private func stage(_ change: (inout CustomFilterSettings) -> Void) {
        guard let index = cache.lighting.filterLayers.firstIndex(where: { $0.id == layerID }),
              var settings = cache.lighting.filterLayers[index].custom else { return }
        change(&settings)
        cache.lighting.filterLayers[index].filter = .custom(settings)
    }
}

/// Metal Studio's parameter panel for a filter: the sliders of the first
/// Post Processing layer that runs the filter being written.
struct StudioFilterParameters: View {
    let appModel: AppModel
    let draft: () -> EmbeddedFormula
    let filterID: String

    private var cache: ControlStateStore { appModel.controlStateStore }
    /// A layer that is drawing, when the filter is on more than one.
    private var layer: PostFilterLayer? {
        let matches = cache.lighting.filterLayers.filter { $0.custom?.effect.id == filterID }
        return matches.first { $0.isVisible } ?? matches.first
    }

    var body: some View {
        if let layer {
            if !layer.isVisible {
                Text("This filter's layer is hidden in Post Processing, so changes here will not show.")
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            CustomFilterParameters(cache: cache, layerID: layer.id)
        } else if cache.lighting.filterLayers.count < PostFilterLayer.maximumCount {
            Text("This filter is not a Post Processing layer yet, so there is nothing for its parameters to drive.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Add as Layer", systemImage: "plus") {
                cache.lighting.filterLayers.append(PostFilterLayer(filter: .custom(CustomFilterSettings(effect: draft()))))
                cache.commitFilterLayers()
            }
        } else {
            Text("Post Processing is full. Remove a layer to try this filter's parameters.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The sliders of the scene's custom atmosphere. Shared by the Effects page
/// and Metal Studio. Parameter edits are uniforms: no recompile.
struct AtmosphereEffectParameters: View {
    let appModel: AppModel

    private var config: SurfaceEffectConfig { appModel.renderSettings.surfaceEffect }
    private var current: EmbeddedFormula? {
        appModel.controlStateStore.display.surfaceEffect?.atmosphere ?? config.atmosphere
    }

    var body: some View {
        if let current {
            EffectControlLayoutView(effect: current, value: { index in
                Binding(get: { config.atmosphereValue(at: index) },
                        set: { value in
                            var next = config
                            next.setAtmosphereValue(value, at: index)
                            appModel.renderSettings.surfaceEffect = next
                            appModel.controlStateStore.display.surfaceEffect = next
                        })
            }) { parameter in
                if parameter.min < parameter.max { EffectSliderRow(
                    icon: "slider.horizontal.3", label: parameter.name.localizedDisplay,
                    value: Binding(get: { config.atmosphereValue(at: parameter.index) },
                                   set: { value in
                                       var next = config
                                       next.setAtmosphereValue(value, at: parameter.index)
                                       appModel.renderSettings.surfaceEffect = next
                                       appModel.controlStateStore.display.surfaceEffect = next
                                   }),
                    range: parameter.min...parameter.max, enabled: .constant(true),
                    onChanged: {
                        // Re-anchor music on a routed parameter, as other sliders do.
                        if current.id == BundledAtmosphereEffects.iterationGlowID, parameter.index == 0 {
                            appModel.controlStateStore.pushEffectParam(ParameterTargetID.Effect.iterationGlowIntensity,
                                                                       value: config.atmosphereValue(at: 0))
                        }
                    }, showToggle: false, allowsRangeOverride: false,
                    step: parameter.step >= 1 && parameter.step.rounded() == parameter.step ? parameter.step : nil) }
            }
            if config.atmosphereReadsSteps {
                Toggle("Glow in Empty Space", isOn: Binding(get: { config.fullStepGlow }, set: { value in
                    var next = config
                    next.fullStepGlow = value
                    appModel.renderSettings.surfaceEffect = next
                    appModel.controlStateStore.display.surfaceEffect = next
                }))
                Text("Fills the open space around shapes with an even glow. Renders slower, most of all in scenes with a lot of empty space.")
                    .font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
