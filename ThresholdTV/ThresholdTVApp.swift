import SwiftUI
import MetalKit

@main
struct ThresholdTVApp: App {
    var body: some Scene {
        WindowGroup { TVGallery() }
    }
}

private struct TVGallery: View {
    @State private var scenes: [FractalPreset] = []
    @State private var index = 0
    @State private var fullScreen = false
    @State private var music = false
    @State private var orbit = true
    @State private var failure: String?
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let failure {
                ContentUnavailableView(failure, systemImage: "display.trianglebadge.exclamationmark")
            } else if scenes.isEmpty {
                ProgressView("Preparing scenes")
            } else {
                SceneSurface(preset: scenes[index], index: index, orbit: orbit, active: phase == .active)
                    .ignoresSafeArea()
                if fullScreen {
                    Color.clear.contentShape(Rectangle()).focusable()
                        .onTapGesture { fullScreen = false }
                        .onExitCommand { fullScreen = false }
                        .onMoveCommand { move in
                            switch move {
                            case .left: step(-1)
                            case .right: step(1)
                            case .up, .down: fullScreen = false
                            default: break
                            }
                        }
                } else {
                    VStack(alignment: .leading, spacing: 22) {
                        Text("THRESHOLD").font(.caption.bold()).tracking(7)
                        Spacer()
                        Text("SCENE  \(index + 1)  /  \(scenes.count)").font(.caption.monospacedDigit())
                        Text(scenes[index].name).font(.largeTitle.bold()).lineLimit(1)
                        HStack(spacing: 30) {
                            Button("Previous", systemImage: "chevron.left") { step(-1) }
                            Button("Next", systemImage: "chevron.right") { step(1) }
                            Button(orbit ? "Hold" : "Orbit", systemImage: orbit ? "pause" : "rotate.3d") { orbit.toggle() }
                            Button("Music", systemImage: "music.note") { music = true }
                            Button("Full screen", systemImage: "arrow.up.left.and.arrow.down.right") { fullScreen = true }
                        }
                        Text("In full screen, swipe left or right to change scenes. Press Back for controls.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(LinearGradient(colors: [.black.opacity(0.55), .clear, .black.opacity(0.95)],
                                               startPoint: .top, endPoint: .bottom).ignoresSafeArea())
                }
            }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $music) { TVMusic() }
        .onChange(of: phase, initial: true) { _, value in
            UIApplication.shared.isIdleTimerDisabled = value == .active
        }
        .task {
            guard scenes.isEmpty else { return }
            guard HeadlessRenderer.shared != nil else {
                failure = "Metal renderer unavailable"
                return
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let urls = Bundle.main.urls(forResourcesWithExtension: "thresh", subdirectory: "Scenes") ?? []
            scenes = urls.compactMap { url in
                guard let data = try? Data(contentsOf: url),
                      let preset = try? SceneFileCodec.decode(FractalPreset.self, from: data, decoder: decoder),
                      preset.fractalType != .custom || preset.embeddedFormula != nil else { return nil }
                return preset
            }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            if scenes.isEmpty { failure = "No playable scenes found" }
        }
    }

    private func step(_ amount: Int) {
        index = (index + amount + scenes.count) % scenes.count
    }
}

private struct SceneSurface: UIViewRepresentable {
    let preset: FractalPreset
    let index: Int
    let orbit: Bool
    let active: Bool

    func makeCoordinator() -> Driver { Driver() }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: HeadlessRenderer.shared?.metalDevice)
        view.depthStencilPixelFormat = .depth32Float
        view.preferredFramesPerSecond = 30
        view.autoResizeDrawable = false
        view.drawableSize = CGSize(width: 1280, height: 720)
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {
        let driver = context.coordinator
        if index != driver.index {
            driver.settings = RenderSettings()
            preset.apply(to: driver.settings)
            driver.base = driver.settings.worldRotation
            driver.angle = 0
            driver.index = index
            driver.formula = preset.embeddedFormula
        }
        driver.last = CACurrentMediaTime()
        view.isPaused = !active || !orbit
        if active && !orbit { view.draw() }
    }

    @MainActor final class Driver: NSObject, MTKViewDelegate {
        var index = -1
        var settings = RenderSettings()
        var formula: EmbeddedFormula?
        var base = simd_quatf(angle: 0, axis: [0, 1, 0])
        var angle: Float = 0
        var last = CACurrentMediaTime()

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
        func draw(in view: MTKView) {
            let now = CACurrentMediaTime()
            if !view.isPaused { angle += Float(min(now - last, 0.1)) * 0.075 }
            last = now
            settings.worldRotation = simd_quatf(angle: angle, axis: [0, 1, 0]) * base
            HeadlessRenderer.shared?.render(snapshot: settings.snapshot(), in: view, formula: formula)
        }
    }
}
