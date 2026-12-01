import SwiftUI

/// An album or a playlist, with Play and Shuffle.
struct CollectionView: View {
    let isAlbum: Bool
    /// The title in the navigation bar, when it isn't the collection's own (Liked songs, History).
    let fixedTitle: String?
    let loader: () async throws -> MusicCollection
    @EnvironmentObject var player: PlayerService
    @State private var collection: MusicCollection?
    @State private var error: String?
    /// A pull to refresh that failed: said in a banner, the songs already shown stay.
    @State private var banner: String?

    init(id: String, isAlbum: Bool) {
        self.isAlbum = isAlbum
        self.fixedTitle = nil
        self.loader = {
            if isAlbum { return try await YTMClient.shared.album(id) }
            return try await YTMClient.shared.playlist(id)
        }
    }

    init(isAlbum: Bool = false, title: String? = nil, loader: @escaping () async throws -> MusicCollection) {
        self.isAlbum = isAlbum
        self.fixedTitle = title
        self.loader = loader
    }

    private var navTitle: String { fixedTitle ?? collection?.title ?? "" }

    var body: some View {
        ZStack {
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
                    if c.tracks.isEmpty {
                        EmptyStateView(icon: "music.note", title: "No songs here yet", message: emptyHint)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .refreshable { await refresh() }
                .transition(.opacity)
            } else if let error {
                ErrorView(message: error) { Task { await load() } }
            } else {
                CollectionSkeleton().transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: collection == nil)
        .inlineBanner($banner)
        .bottomBarInset()
        .background(AmbientTint())
        .navigationTitle(navTitle)
        .navigationBarTitleDisplayMode(.inline)
        .task { if collection == nil { await load() } }
    }

    private var emptyHint: String {
        if fixedTitle == LibraryKind.likedSongs.title { return "Songs you like on YouTube Music show up here." }
        if fixedTitle == LibraryKind.history.title { return "Songs you play on YouTube Music show up here." }
        return isAlbum ? "This album has no songs to play." : "This playlist is empty."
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

    /// Loads the page, or reloads it keeping the songs on screen until the new ones arrive.
    private func load() async {
        if collection == nil { error = nil }
        do {
            let loaded = try await loader()
            collection = loaded
            error = nil
        } catch {
            if isCancellation(error) { return }
            if collection == nil {
                self.error = friendlyMessage(error)
            } else {
                banner = "Couldn't refresh. " + friendlyMessage(error)
                Haptics.failure()
            }
        }
    }

    /// Pull to refresh. The fetch runs in its own task: a refresh's task is cancelled when the
    /// list redraws, which would otherwise throw the reload away halfway.
    private func refresh() async {
        await Task { await load() }.value
    }
}
