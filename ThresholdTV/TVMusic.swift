import AVFAudio
import MusicKit
import SwiftUI

struct TVMusic: View {
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var songs: [Song] = []
    @State private var message = ""
    @State private var busy = false
    @ObservedObject private var state = ApplicationMusicPlayer.shared.state
    private let player = ApplicationMusicPlayer.shared

    var body: some View {
        NavigationStack {
            List {
                Section("Apple Music") {
                    TextField("Artist or song", text: $query)
                        .onSubmit { search() }
                    Button("Search Apple Music") { search() }
                        .disabled(busy || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if busy { ProgressView() }
                    if !message.isEmpty { Text(message) }
                    if let entry = player.queue.currentEntry {
                        Text(entry.title).font(.headline)
                        HStack {
                            Button("Previous") { perform { try await ApplicationMusicPlayer.shared.skipToPreviousEntry() } }
                            Button(state.playbackStatus == .playing ? "Pause" : "Play") { togglePlayback() }
                            Button("Next") { perform { try await ApplicationMusicPlayer.shared.skipToNextEntry() } }
                        }.buttonStyle(.bordered)
                    }
                }
                Section("Spotify • External playback") {
                    Text("Start Spotify on Apple TV or choose a speaker from Spotify Connect on your phone. Return to Threshold for visuals. Hold the TV button for Control Center or use Spotify on your phone to control playback.")
                    Button("Use external playback") {
                        if player.queue.currentEntry != nil {
                            player.stop()
                            do {
                                try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                            } catch {
                                message = error.localizedDescription
                                return
                            }
                        }
                        dismiss()
                    }
                    .disabled(busy)
                }
                ForEach(songs) { song in
                    Button {
                        perform {
                            player.queue = ApplicationMusicPlayer.Queue(for: songs, startingAt: song)
                            try await ApplicationMusicPlayer.shared.play()
                        }
                    } label: {
                        VStack(alignment: .leading) {
                            Text(song.title)
                            Text(song.artistName).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Music")
            .toolbar { Button("Done") { dismiss() } }
            .onPlayPauseCommand { if player.queue.currentEntry != nil { togglePlayback() } }
        }
    }

    private func togglePlayback() {
        if state.playbackStatus == .playing { player.pause() }
        else { perform { try await ApplicationMusicPlayer.shared.play() } }
    }

    private func search() {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        perform {
            songs = []
            guard await MusicAuthorization.request() == .authorized else {
                message = "Allow Apple Music access in Settings to search."
                return
            }
            guard try await MusicSubscription.current.canPlayCatalogContent else {
                message = "Catalog playback requires an Apple Music subscription."
                return
            }
            var request = MusicCatalogSearchRequest(term: term, types: [Song.self])
            request.limit = 20
            songs = Array(try await request.response().songs)
            if songs.isEmpty { message = "No songs found." }
        }
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        message = ""
        Task {
            defer { busy = false }
            do { try await action() }
            catch { message = error.localizedDescription }
        }
    }
}
