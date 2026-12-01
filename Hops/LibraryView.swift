import SwiftUI

struct LibraryView: View {
    @EnvironmentObject var player: PlayerService
    @EnvironmentObject var auth: AuthService

    var body: some View {
        NavigationStack {
            List {
                if auth.expired {
                    Section {
                        Text("YouTube signed you out. Sign in again to see your library.").font(.subheadline)
                        Button("Sign in again") { auth.showSignIn = true }
                    }
                }

                if auth.signedIn {
                    Section("Your music") {
                        ForEach([LibraryKind.likedSongs, .playlists, .albums, .artists, .history], id: \.self) { kind in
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

                if !player.recent.isEmpty {
                    Section {
                        ForEach(player.recent) { track in
                            Button { player.play(track, in: player.recent) } label: {
                                TrackRow(track: track, highlighted: player.current?.id == track.id)
                            }
                            .buttonStyle(.plain)
                        }
                    } header: {
                        HStack {
                            Text("Recently played")
                            Spacer()
                            Button("Clear") { player.clearRecent() }.font(.caption)
                        }
                    }
                }

                if auth.signedIn {
                    Section {
                        Button("Sign out", role: .destructive) { auth.signOut() }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .bottomBarInset()
            .background(AmbientTint(tab: .library))
            .navigationTitle("Library")
            .navigationDestination(for: Route.self) { RouteView(route: $0) }
        }
    }
}

/// One of the signed-in lists: songs open like a playlist, the rest as a list of pages.
struct LibraryListView: View {
    let kind: LibraryKind

    var body: some View {
        switch kind {
        case .likedSongs:
            CollectionView { try await YTMClient.shared.likedSongs() }
                .navigationTitle(kind.title)
        case .history:
            CollectionView { try await YTMClient.shared.history() }
                .navigationTitle(kind.title)
        case .playlists:
            LibraryCardsView(title: kind.title) { try await YTMClient.shared.libraryPlaylists() }
        case .albums:
            LibraryCardsView(title: kind.title) { try await YTMClient.shared.libraryAlbums() }
        case .artists:
            LibraryCardsView(title: kind.title) { try await YTMClient.shared.libraryArtists() }
        }
    }
}

struct LibraryCardsView: View {
    let title: String
    let loader: () async throws -> [Card]
    @State private var cards: [Card]?
    @State private var error: String?

    var body: some View {
        Group {
            if let cards {
                if cards.isEmpty {
                    Text("Nothing here yet").foregroundStyle(.secondary)
                } else {
                    List {
                        ForEach(Array(cards.enumerated()), id: \.offset) { _, card in
                            if case .route(let r) = card.kind {
                                NavigationLink(value: r) { CardRow(card: card) }
                            }
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            } else if let error {
                ErrorView(message: error) { Task { await load() } }
            } else {
                ProgressView()
            }
        }
        .bottomBarInset()
        .background(AmbientTint())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task { if cards == nil { await load() } }
    }

    private func load() async {
        error = nil
        do { cards = try await loader() }
        catch { if !isCancellation(error) { self.error = error.localizedDescription } }
    }
}
