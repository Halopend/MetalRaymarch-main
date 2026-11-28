import Foundation

extension Renderer {
    func renderLoop() async {
        defer { stopRendering() }
        while !Task.isCancelled, !hasStopped {
            // Yield to the actor's executor once per frame so queued actor jobs
            // (e.g. activateEmbeddedFormula, prewarm handlers) can run between
            // frames. Without this, the infinite render loop monopolises the
            // Renderer actor's serial executor and any external `await
            // renderer.foo()` call deadlocks forever.
            await Task.yield()
            guard !Task.isCancelled, !hasStopped else { return }

            if !appModel.isAppActive {
                // Cooperative sleep so the actor executor can still service
                // queued jobs while the app is inactive.
                try? await Task.sleep(nanoseconds: 50_000_000)
                continue
            }
            if layerRenderer.state == .invalidated {
                if RENDERER_DEBUG { print("Layer is invalidated") }
                updateImmersiveSpaceStateIfNeeded(.closed)
                return
            } else if layerRenderer.state == .paused {
                updateImmersiveSpaceStateIfNeeded(.inTransition)
                try? await Task.sleep(nanoseconds: 50_000_000)
                continue
            } else {
                updateImmersiveSpaceStateIfNeeded(.open)

                if shouldCaptureScreenshot {
                    shouldCaptureScreenshot = false
                    // renderScreenshot() is non-blocking: it uses addCompletedHandler
                    // to resume the pending continuation after GPU finishes
                    renderScreenshot()
                }

                autoreleasepool {
                    self.renderFrame()
                }
                if emptyFrameQueryBackoffPending {
                    emptyFrameQueryBackoffPending = false
                    try? await Task.sleep(for: Self.emptyFrameQueryBackoff,
                                          tolerance: Self.emptyFrameQueryBackoffTolerance)
                }
            }
        }
    }

    // MARK: - Empty frame queries

    /// How long the loop sleeps after `queryNextFrame()` returns nil.
    ///
    /// Nil means the compositor's frame pool is exhausted: every frame it
    /// lends out is still in flight, and another becomes available only when
    /// the compositor retires one, at most once per display refresh (11.1 ms
    /// at 90 Hz). Before this back-off the loop went straight back to
    /// `Task.yield()`, which on `RendererTaskExecutor` (a dedicated
    /// userInteractive, priority-1.0 thread) re-enqueues the job and runs it
    /// at once: a busy spin on a CPU core for the rest of the refresh, which
    /// on a headset is heat and battery for nothing.
    ///
    /// A sleep of 0.75 ms (0.25 ms tolerance) parks the thread on its
    /// semaphore instead. It costs at most ~1 ms of extra latency in picking
    /// up the next frame, and that latency is normally absorbed entirely: a
    /// frame obtained early then waits in `LayerRenderer.Clock().wait(until:
    /// optimalInputTime)` anyway, which is typically several ms away. The
    /// sleep is a cooperative `Task.sleep`, so queued Renderer actor jobs
    /// (formula activation, pipeline handlers) still run during it.
    static let emptyFrameQueryBackoff: Duration = .microseconds(750)
    static let emptyFrameQueryBackoffTolerance: Duration = .microseconds(250)

    /// `queryNextFrame()` returned nil: count it (frame breakdown, probe,
    /// perf log) and ask the loop to back off before the next query.
    func noteEmptyFrameQuery() {
        emptyFrameQueries += 1
        emptyFrameQueryBackoffPending = true
    }

    /// Empty queries since the previous frame, for that frame's breakdown.
    func takeEmptyFrameQueries() -> Int {
        defer { emptyFrameQueries = 0 }
        return emptyFrameQueries
    }

    private func updateImmersiveSpaceStateIfNeeded(_ state: AppModel.ImmersiveSpaceState) {
        guard lastImmersiveSpaceState != state else { return }
        lastImmersiveSpaceState = state
        Task { @MainActor in
            appModel.updateImmersiveSpaceState(state, renderLoopID: renderLoopID)
        }
    }
}
