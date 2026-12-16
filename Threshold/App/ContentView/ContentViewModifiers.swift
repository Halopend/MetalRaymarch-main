//
//  ContentViewModifiers.swift
//  MetalProject
//
//  Platform-gated SwiftUI helpers shared by ContentView and its extracted
//  component views. Extracted from ContentView.swift during the Phase 3
//  architecture refactor.
//

import SwiftUI

extension View {
    @ViewBuilder
    func thresholdGlassBackground(cornerRadius: CGFloat, isEnabled: Bool = true) -> some View {
#if os(visionOS)
        controlPanelSurface(in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
                            system: Color.clear)
            .glassBackgroundEffect(in: .rect(cornerRadius: cornerRadius),
                                   displayMode: isEnabled ? .always : .never)
#else
        self
#endif
    }

    @ViewBuilder
    func thresholdTopDockOrnament<Content: View>(
        isVisible: Bool,
        @ViewBuilder content: () -> Content
    ) -> some View {
#if os(visionOS)
        ornament(
            visibility: isVisible ? .visible : .hidden,
            attachmentAnchor: .scene(.top),
            contentAlignment: .bottom,
            ornament: { content().background(ShaderInputObserver()) }
        )
#else
        self
#endif
    }
}
