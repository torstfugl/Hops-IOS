import SwiftUI

struct LibraryView: View {
    @EnvironmentObject var player: PlayerService
    @EnvironmentObject var auth: AuthService
    @Environment(\.toasts) private var toasts
    @State private var confirmSignOut = false
    @State private var confirmClearRecent = false
    @AppStorage(DownloadsFeature.key) private var downloadsEnabled = true

    var body: some View {
        ZStack {
            List {
                if auth.expired {
                    Section {
                        Text("YouTube signed you out. Sign in again to see your library.").font(.subheadline)
                        Button("Sign in again") { auth.showSignIn = true }
                    }
                }

                if auth.signedIn {
                    Section("Your music") {
                        ForEach([LibraryKind.likedSongs, .savedSongs, .playlists, .albums, .artists, .history], id: \.self) { kind in
                            NavigationLink(value: Route.library(kind)) { Label(kind.title, systemImage: kind.icon) }
                        }
                    }
                } else {
                    Section {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Sign in to see your liked songs, playlists, albums and artists, and get your own mixes on Home.")
                                .font(.subheadline).foregroundStyle(.secondary)
                            Button { auth.showSignIn = true } label: {
                                Label("Sign in with Google", systemImage: "person.crop.circle").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(AccentButtonStyle())
                        }
                        .padding(.vertical, 6)
                    }
                }

                if downloadsEnabled {
                    Section("On this iPhone") {
                        NavigationLink(value: Route.downloads) { DownloadsLinkLabel() }
                    }
                }

                if player.recent.isEmpty {
                    Section("Recently played") {
                        Label("Songs you play show up here.", systemImage: "clock.arrow.circlepath")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Section {
                        ForEach(player.recent) { track in
                            recentRow(track)
                        }
                    } header: {
                        HStack {
                            Text("Recently played")
                            Spacer()
                            Button("Clear") { confirmClearRecent = true }.font(.caption)
                        }
                    }
                }

                if auth.signedIn {
                    Section {
                        Button("Sign out", role: .destructive) { confirmSignOut = true }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .bottomBarInset()
            .background(AmbientTint(tab: .library))
            .navigationTitle("Library")
            // On the list, not on the buttons: their rows are rebuilt as Recently played changes.
            .confirmationDialog("Clear recently played?", isPresented: $confirmClearRecent, titleVisibility: .visible) {
                Button("Clear recently played", role: .destructive) {
                    player.clearRecent()
                    toasts?.show("Recently played cleared", icon: "trash")
                }
            } message: {
                Text("The songs under Recently played are removed from this iPhone.")
            }
        }
        // One dialog per view: the sign-out one sits on the container around the list.
        .confirmationDialog("Sign out of YouTube Music?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { auth.signOut() }
        }
    }

    /// A song plays when tapped; its "⋯" (a button of its own: both are borderless, so a
    /// List row doesn't hand one's tap to the other) opens the song menu.
    private func recentRow(_ track: Track) -> some View {
        let highlighted: Bool = player.current?.id == track.id
        return HStack(spacing: 4) {
            Button { player.play(track, in: player.recent) } label: {
                TrackRow(track: track, highlighted: highlighted).foregroundStyle(.primary)
            }
            .buttonStyle(.borderless)
            SongMoreButton(track: track)
        }
        .songRowActions(track)
    }
}

/// One of the signed-in lists: songs open like a playlist, the rest as a list of pages.
struct LibraryListView: View {
    let kind: LibraryKind
    @Environment(\.songActions) private var songActions

    var body: some View {
        switch kind {
        case .likedSongs:
            // Liked Music, read a page at a time; its songs show as liked in the hearts.
            CollectionView(title: kind.title, cap: YTMClient.playlistLimit(YTMClient.likedMusicId), onSongs: markLiked) {
                try await YTMClient.shared.likedMusicStart()
            }
        case .savedSongs:
            CollectionView(title: kind.title, cap: 5000) { try await YTMClient.shared.savedSongsStart() }
        case .history:
            CollectionView(title: kind.title) { try await YTMClient.shared.history() }
        case .playlists:
            LibraryCardsView(kind: kind) { try await YTMClient.shared.libraryPlaylists() }
        case .albums:
            LibraryCardsView(kind: kind) { try await YTMClient.shared.libraryAlbums() }
        case .artists:
            LibraryCardsView(kind: kind) { try await YTMClient.shared.libraryArtists() }
        }
    }

    /// Songs Liked Music lists are liked: Now Playing's heart and the menus say so.
    private var markLiked: (@MainActor ([Track]) -> Void)? {
        guard let center = songActions else { return nil }
        return { tracks in center.noteLiked(tracks.map { $0.id }) }
    }
}

struct LibraryCardsView: View {
    let kind: LibraryKind
    let loader: () async throws -> [Card]
    @State private var cards: [Card]?
    @State private var error: String?
    /// A pull to refresh that failed: said in a banner, the list already shown stays.
    @State private var banner: String?

    var body: some View {
        ZStack {
            if let cards {
                // A List even when empty, so an empty library can still be pulled to refresh.
                List {
                    if cards.isEmpty {
                        EmptyStateView(icon: kind.icon, title: "No \(kind.title.lowercased()) yet", message: emptyHint)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                    ForEach(Array(cards.enumerated()), id: \.offset) { _, card in
                        if case .route(let r) = card.kind {
                            NavigationLink(value: r) { CardRow(card: card) }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .refreshable { await refresh() }
                .transition(.opacity)
            } else if let error {
                ErrorView(message: error) { Task { await load() } }
            } else {
                ListSkeleton(round: kind == .artists).transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: cards == nil)
        .inlineBanner($banner)
        .bottomBarInset()
        .background(AmbientTint())
        .navigationTitle(kind.title)
        .navigationBarTitleDisplayMode(.inline)
        .task { if cards == nil { await load() } }
    }

    private var emptyHint: String {
        switch kind {
        case .playlists: return "Playlists you make or save on YouTube Music show up here."
        case .albums: return "Albums you add to your library on YouTube Music show up here."
        case .artists: return "Artists you subscribe to on YouTube Music show up here."
        case .likedSongs, .savedSongs, .history: return "Pull down to check again."
        }
    }

    /// Loads the list, or reloads it keeping the current one on screen until the new one arrives.
    private func load() async {
        if cards == nil { error = nil }
        do {
            let loaded = try await loader()
            cards = loaded
            error = nil
        } catch {
            if isCancellation(error) { return }
            if cards == nil {
                self.error = friendlyMessage(error)
            } else {
                banner = "Couldn't refresh. " + friendlyMessage(error)
                Haptics.failure()
            }
        }
    }

    /// Pull to refresh, in its own task so a redraw of the list can't cancel it halfway.
    private func refresh() async {
        await Task { await load() }.value
    }
}
