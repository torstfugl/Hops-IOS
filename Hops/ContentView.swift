import SwiftUI

struct ContentView: View {
    @EnvironmentObject var player: PlayerService
    @State private var query = ""
    @State private var results: [Track] = []
    @State private var searching = false
    @State private var searchError: String?
    @State private var showNowPlaying = false

    var body: some View {
        NavigationStack {
            List {
                if let searchError {
                    Text(searchError).foregroundStyle(.red)
                }
                ForEach(results) { track in
                    Button { player.play(track, in: results) } label: { TrackRow(track: track, highlighted: player.current?.id == track.id) }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button { player.playNext(track) } label: { Label("Play next", systemImage: "text.insert") }
                            Button { player.addToQueue(track) } label: { Label("Add to queue", systemImage: "text.append") }
                        }
                }
            }
            .listStyle(.plain)
            .overlay {
                if searching { ProgressView() }
                else if results.isEmpty && searchError == nil {
                    ContentUnavailableLabel()
                }
            }
            .navigationTitle("Hops")
            .searchable(text: $query, prompt: "Songs, artists, albums")
            .onSubmit(of: .search) { Task { await search() } }
            .safeAreaInset(edge: .bottom) {
                if player.current != nil { MiniPlayer(open: { showNowPlaying = true }) }
            }
            .sheet(isPresented: $showNowPlaying) {
                NowPlayingView().environmentObject(player)
            }
        }
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        searching = true
        searchError = nil
        defer { searching = false }
        do { results = try await YTMClient.shared.searchSongs(q) }
        catch { searchError = error.localizedDescription }
    }
}

private struct ContentUnavailableLabel: View {
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "music.note").font(.system(size: 40)).foregroundStyle(.secondary)
            Text("Search for a song").foregroundStyle(.secondary)
        }
    }
}

struct TrackRow: View {
    let track: Track
    var highlighted = false

    var body: some View {
        HStack(spacing: 12) {
            Artwork(url: track.thumbnail).frame(width: 48, height: 48).clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title).lineLimit(1).foregroundStyle(highlighted ? Color.accentColor : .primary)
                Text(track.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if let d = track.duration { Text(formatTime(d)).font(.caption).monospacedDigit().foregroundStyle(.secondary) }
        }
        .contentShape(Rectangle())
    }
}

struct Artwork: View {
    let url: URL?
    var body: some View {
        AsyncImage(url: url) { phase in
            switch phase {
            case .success(let image): image.resizable().aspectRatio(contentMode: .fill)
            default: Rectangle().fill(.quaternary).overlay(Image(systemName: "music.note").foregroundStyle(.secondary))
            }
        }
    }
}

struct MiniPlayer: View {
    @EnvironmentObject var player: PlayerService
    let open: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Artwork(url: player.current?.thumbnail).frame(width: 40, height: 40).clipShape(RoundedRectangle(cornerRadius: 5))
            VStack(alignment: .leading, spacing: 1) {
                Text(player.current?.title ?? "").lineLimit(1).font(.subheadline.weight(.medium))
                Text(player.current?.artist ?? "").lineLimit(1).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if player.isLoading { ProgressView() }
            Button { player.togglePlay() } label: { Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.title3) }
            Button { player.next() } label: { Image(systemName: "forward.fill").font(.title3) }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.regularMaterial)
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
    }
}

func formatTime(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let s = Int(seconds)
    return String(format: "%d:%02d", s / 60, s % 60)
}
