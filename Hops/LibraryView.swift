import SwiftUI

struct LibraryView: View {
    @EnvironmentObject var player: PlayerService
    @EnvironmentObject var auth: AuthService
    @Environment(\.toasts) private var toasts
    /// Bumped by a tap on Library in the tab bar while this page is in front: back to the top.
    @Environment(\.scrollToTopTick) private var scrollToTopTick
    @State private var confirmSignOut = false
    @State private var confirmClearRecent = false
    @AppStorage(DownloadsFeature.key) private var downloadsEnabled = true

    private static let topID = "library-top"

    var body: some View {
        ZStack {
            ScrollViewReader { proxy in
                ScrollView {
                    sections
                }
                .onChange(of: scrollToTopTick) { _ in
                    withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(Self.topID, anchor: .top) }
                }
            }
            .bottomBarInset()
            .background(AmbientTint(tab: .library))
            .navigationTitle("Library")
            .onChange(of: auth.epoch) { LibraryCounts.shared.reset(epoch: $0) }
            // On the scroll view, not on the buttons: the card's rows are rebuilt as Recently played changes.
            .confirmationDialog("Clear recently played?", isPresented: $confirmClearRecent, titleVisibility: .visible) {
                Button("Clear recently played", role: .destructive) {
                    withAnimation(.easeInOut(duration: 0.25)) { player.clearRecent() }
                    toasts?.show("Recently played cleared", icon: "trash")
                }
            } message: {
                Text("The songs under Recently played are removed from this iPhone.")
            }
        }
        // One dialog per view: the sign-out one sits on the container around the scroll view.
        .confirmationDialog("Sign out of YouTube Music?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { auth.signOut() }
        }
    }

    private var sections: some View {
        VStack(alignment: .leading, spacing: 28) {
            Color.clear.frame(height: 1).id(Self.topID).accessibilityHidden(true)
            accountSection
            if !tiles.isEmpty {
                LibraryTileGrid(items: tiles, baseDelay: 0.04)
                    .padding(.horizontal, 16)
            }
            recentSection
                .padding(.horizontal, 16)
                .fadeIn(delay: 0.24)
            if auth.signedIn {
                LibrarySignOutButton { confirmSignOut = true }
                    .padding(.top, 4)
                    .fadeIn(delay: 0.3)
            }
        }
        .padding(.top, 2)
        .padding(.bottom, 24)
    }

    /// The lists once signed in, then Downloads (when they are switched on).
    private var tiles: [LibraryTileItem] {
        var items: [LibraryTileItem] = auth.signedIn ? LibraryTileCatalog.signedIn : []
        if downloadsEnabled { items.append(LibraryTileCatalog.downloads) }
        return items
    }

    // MARK: Account

    @ViewBuilder private var accountSection: some View {
        if auth.expired {
            LibraryAccountCard(icon: "exclamationmark.triangle.fill",
                               from: LibraryTint.warning, to: LibraryTint.destructive,
                               title: "Signed out",
                               subtitle: "YouTube ended the session",
                               buttonTitle: "Sign in again",
                               action: { auth.showSignIn = true })
                .padding(.horizontal, 16)
                .fadeIn(delay: 0)
        } else if !auth.signedIn {
            LibraryAccountCard(icon: "person.crop.circle.fill",
                               from: LibraryTint.account, to: LibraryTint.appearance,
                               title: "Your library",
                               subtitle: "Likes, playlists, albums and artists",
                               buttonTitle: "Sign in with Google",
                               action: { auth.showSignIn = true })
                .padding(.horizontal, 16)
                .fadeIn(delay: 0)
        }
    }

    // MARK: Recently played

    @ViewBuilder private var recentSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if player.recent.isEmpty {
                SearchHomeHeader(title: "Recently played")
                LibraryRecentEmptyCard()
            } else {
                SearchHomeHeader(title: "Recently played", actionTitle: "Clear", action: askClearRecent)
                LibraryRecentCard()
            }
        }
    }

    private func askClearRecent() {
        Haptics.selection()
        confirmClearRecent = true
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
    @EnvironmentObject private var auth: AuthService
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
        case .playlists: return "Made or saved on YouTube Music"
        case .albums: return "Saved on YouTube Music"
        case .artists: return "Subscribed on YouTube Music"
        case .likedSongs, .savedSongs, .history: return "Pull down to refresh"
        }
    }

    /// Loads the list, or reloads it keeping the current one on screen until the new one arrives.
    @MainActor private func load() async {
        if cards == nil { error = nil }
        let epoch: Int = auth.epoch
        do {
            let loaded = try await loader()
            cards = loaded
            error = nil
            LibraryCounts.shared.note(kind, count: Self.pageCount(loaded), epoch: epoch)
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

    /// The cards that open a page (the ones the list shows), for the tile on Library.
    private static func pageCount(_ cards: [Card]) -> Int {
        var n = 0
        for card in cards {
            if case .route = card.kind { n += 1 }
        }
        return n
    }

    /// Pull to refresh, in its own task so a redraw of the list can't cancel it halfway.
    private func refresh() async {
        await Task { await load() }.value
    }
}
