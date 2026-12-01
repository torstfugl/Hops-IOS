import SwiftUI

/// An album or a playlist, with Play and Shuffle.
struct CollectionView: View {
    let isAlbum: Bool
    let loader: () async throws -> MusicCollection
    @EnvironmentObject var player: PlayerService
    @State private var collection: MusicCollection?
    @State private var error: String?

    init(id: String, isAlbum: Bool) {
        self.isAlbum = isAlbum
        self.loader = {
            if isAlbum { return try await YTMClient.shared.album(id) }
            return try await YTMClient.shared.playlist(id)
        }
    }

    init(isAlbum: Bool = false, loader: @escaping () async throws -> MusicCollection) {
        self.isAlbum = isAlbum
        self.loader = loader
    }

    var body: some View {
        Group {
            if let c = collection {
                List {
                    header(c).listRowSeparator(.hidden)
                    ForEach(Array(c.tracks.enumerated()), id: \.offset) { i, t in
                        Button { player.play(t, in: c.tracks) } label: {
                            TrackRow(track: t, highlighted: player.current?.id == t.id, number: isAlbum ? i + 1 : nil)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button { player.playNext(t) } label: { Label("Play next", systemImage: "text.insert") }
                            Button { player.addToQueue(t) } label: { Label("Add to queue", systemImage: "text.append") }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            } else if let error {
                ErrorView(message: error) { Task { await load() } }
            } else {
                ProgressView()
            }
        }
        .bottomBarInset()
        .background(AmbientTint())
        .navigationBarTitleDisplayMode(.inline)
        .task { if collection == nil { await load() } }
    }

    private func header(_ c: MusicCollection) -> some View {
        VStack(spacing: 10) {
            Artwork(url: c.thumbnail)
                .frame(width: 230, height: 230)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .shadow(radius: 10, y: 5)
            Text(c.title).font(.title2.bold()).multilineTextAlignment(.center)
            if !c.subtitle.isEmpty { Text(c.subtitle).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center) }
            HStack(spacing: 12) {
                Button { player.playCollection(c.tracks, shuffled: false) } label: {
                    Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(AccentButtonStyle())
                Button { player.playCollection(c.tracks, shuffled: true) } label: {
                    Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    private func load() async {
        error = nil
        do {
            collection = try await loader()
        } catch {
            if !isCancellation(error) { self.error = error.localizedDescription }
        }
    }
}
