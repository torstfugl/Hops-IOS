import SwiftUI

/// An album or a playlist, with Play and Shuffle.
struct CollectionView: View {
    let isAlbum: Bool
    /// The title in the navigation bar, when it isn't the collection's own (Liked songs, History).
    let fixedTitle: String?
    /// The page's own route (nil for Liked songs and History): song menus leave out "Go to"
    /// it, and a playlist's songs can be taken out of it.
    let route: Route?
    let loader: () async throws -> MusicCollection
    /// A list read a page at a time (playlists, Liked songs): its first page, shown at once,
    /// and the token for the next; later pages are appended as they arrive, up to `pageCap`
    /// songs. When set, `loader` is not used.
    let pagedLoader: (() async throws -> (MusicCollection, String?))?
    let pageCap: Int
    /// Each batch of songs as it arrives (Liked songs marks them liked, for the hearts).
    let onSongs: (@MainActor ([Track]) -> Void)?
    @EnvironmentObject var player: PlayerService
    @State private var collection: MusicCollection?
    @State private var error: String?
    /// A pull to refresh that failed: said in a banner, the songs already shown stay.
    @State private var banner: String?
    /// The description shown whole (it starts clamped to a few lines).
    @State private var descriptionExpanded = false
    /// Counts loads, so a page of an older load (a refresh started meanwhile) is dropped.
    @State private var loadGeneration = 0
    /// Later pages are still coming in.
    @State private var loadingMore = false
    /// The next page's token when reading the pages was cut short (the screen went away).
    @State private var pendingToken: String?
    @AppStorage(DownloadsFeature.key) private var downloadsEnabled = true

    init(id: String, isAlbum: Bool) {
        self.isAlbum = isAlbum
        self.fixedTitle = nil
        self.route = isAlbum ? Route.album(id) : Route.playlist(id)
        self.loader = {
            if isAlbum { return try await YTMClient.shared.album(id) }
            return try await YTMClient.shared.playlist(id)
        }
        if isAlbum {
            self.pagedLoader = nil
        } else {
            self.pagedLoader = { try await YTMClient.shared.playlistStart(id) }
        }
        self.pageCap = YTMClient.playlistLimit(id)
        self.onSongs = nil
    }

    init(isAlbum: Bool = false, title: String? = nil, loader: @escaping () async throws -> MusicCollection) {
        self.isAlbum = isAlbum
        self.fixedTitle = title
        self.route = nil
        self.loader = loader
        self.pagedLoader = nil
        self.pageCap = 0
        self.onSongs = nil
    }

    /// One of the account's song lists read a page at a time (Liked songs, Saved songs).
    init(title: String, cap: Int, onSongs: (@MainActor ([Track]) -> Void)? = nil,
         pages: @escaping () async throws -> (MusicCollection, String?)) {
        self.isAlbum = false
        self.fixedTitle = title
        self.route = nil
        self.loader = { try await pages().0 }
        self.pagedLoader = pages
        self.pageCap = cap
        self.onSongs = onSongs
    }

    private var navTitle: String { fixedTitle ?? collection?.title ?? "" }

    var body: some View {
        ZStack {
            if let c = collection {
                List {
                    header(c)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    ForEach(Array(c.tracks.enumerated()), id: \.offset) { i, t in
                        songRow(t, at: i, in: c)
                            .listRowBackground(Color.clear)
                    }
                    if loadingMore {
                        HStack {
                            Spacer()
                            ProgressView()
                            Spacer()
                        }
                        .padding(.vertical, 12)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .accessibilityLabel("Loading more songs")
                    }
                    if c.tracks.isEmpty && !loadingMore {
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
        .toolbar { shareItem }
        .task {
            if collection == nil {
                await load()
            } else if let token = pendingToken {
                await resume(token)
            }
        }
    }

    /// music.youtube.com's link to this album or playlist, when it has a public page.
    private var shareURL: URL? {
        guard let route else { return nil }
        return MusicLinks.url(for: route)
    }

    private var shareItem: some ToolbarContent {
        ToolbarItem(placement: .navigationBarTrailing) {
            if let url = shareURL {
                ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                    .accessibilityLabel(isAlbum ? "Share album" : "Share playlist")
            }
        }
    }

    /// "12 songs, 43 min" (the minutes only when the songs say how long they are).
    private func details(_ c: MusicCollection) -> String? {
        let count: Int = c.tracks.count
        guard count > 0 else { return nil }
        let songs: String = count == 1 ? "1 song" : "\(count) songs"
        var total: Double = 0
        for t in c.tracks { total += t.duration ?? 0 }
        guard total >= 60 else { return songs }
        let minutes = Int((total / 60).rounded())
        if minutes >= 60 { return "\(songs), \(minutes / 60) h \(minutes % 60) min" }
        return "\(songs), \(minutes) min"
    }

    private var descriptionLimit: Int? { descriptionExpanded ? nil : 3 }

    private func descriptionView(_ text: String) -> some View {
        VStack(spacing: 2) {
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(descriptionLimit)
            if text.count > 140 {
                Button(descriptionExpanded ? "Less" : "More") {
                    withAnimation(.easeInOut(duration: 0.2)) { descriptionExpanded.toggle() }
                }
                .font(.footnote.weight(.semibold))
                .buttonStyle(.borderless)
            }
        }
        .padding(.horizontal, 8)
    }

    private var menuContext: SongMenuContext {
        if let route { return .page(route) }
        return .list
    }

    /// A song plays when tapped; its "⋯" (a button of its own: both are borderless, so a
    /// List row doesn't hand one's tap to the other) opens the song menu.
    private func songRow(_ t: Track, at i: Int, in c: MusicCollection) -> some View {
        let number: Int? = isAlbum ? i + 1 : nil
        let highlighted: Bool = player.current?.id == t.id
        return HStack(spacing: 4) {
            Button { player.play(t, in: c.tracks) } label: {
                TrackRow(track: t, highlighted: highlighted, number: number).foregroundStyle(.primary)
            }
            .buttonStyle(.borderless)
            SongMoreButton(track: t, context: menuContext, onRemoved: { dropRow($0) })
        }
        .songRowActions(t, in: menuContext, onRemoved: { dropRow($0) })
    }

    /// A song taken out of this playlist from its menu: its row goes.
    private func dropRow(_ t: Track) {
        guard let entry = t.setVideoId else { return }
        withAnimation(.easeInOut(duration: 0.25)) {
            collection?.tracks.removeAll { $0.setVideoId == entry }
        }
    }

    private var emptyHint: String {
        if fixedTitle == LibraryKind.likedSongs.title { return "Liked on YouTube Music" }
        if fixedTitle == LibraryKind.savedSongs.title { return "Saved on YouTube Music" }
        if fixedTitle == LibraryKind.history.title { return "Played on YouTube Music" }
        return isAlbum ? "No songs to play" : "Empty playlist"
    }

    private func header(_ c: MusicCollection) -> some View {
        VStack(spacing: 10) {
            Artwork(url: c.thumbnail)
                .frame(width: 230, height: 230)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .shadow(radius: 10, y: 5)
            Text(c.title).font(.title2.bold()).multilineTextAlignment(.center)
            if !c.subtitle.isEmpty { Text(c.subtitle).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center) }
            if let line = details(c) { Text(line).font(.footnote).foregroundStyle(.secondary) }
            if let d = c.description, !d.isEmpty { descriptionView(d) }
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
            if downloadsEnabled && !c.tracks.isEmpty {
                CollectionDownloadButton(tracks: c.tracks)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    /// Loads the page, or reloads it keeping the songs on screen until the new ones arrive.
    @MainActor private func load() async {
        loadGeneration += 1
        let generation: Int = loadGeneration
        // An older load still appending pages stops at its next page and leaves this alone.
        loadingMore = false
        if collection == nil { error = nil }
        do {
            if let pagedLoader {
                try await loadPaged(pagedLoader, generation: generation)
            } else {
                let loaded = try await loader()
                guard generation == loadGeneration else { return }
                collection = loaded
                error = nil
            }
        } catch {
            if isCancellation(error) { return }
            guard generation == loadGeneration else { return }
            if collection == nil {
                self.error = friendlyMessage(error)
            } else {
                banner = "Couldn't refresh. " + friendlyMessage(error)
                Haptics.failure()
            }
        }
    }

    /// A list read a page at a time. A first load shows the first page at once and appends
    /// each later one as it arrives; a reload keeps the songs on screen and swaps in the
    /// whole new list at the end (so the list doesn't shrink to a page and grow again).
    /// On a first load, a later page that fails ends the list there (`playlistPage`).
    @MainActor private func loadPaged(_ start: () async throws -> (MusicCollection, String?), generation: Int) async throws {
        let (first, token) = try await start()
        guard generation == loadGeneration else { return }
        onSongs?(first.tracks)
        if collection == nil {
            collection = first
            error = nil
            await appendPages(from: token, generation: generation)
            return
        }
        var c: MusicCollection = first
        var next: String? = token
        var seen = Set<String>()
        while c.tracks.count < pageCap, let t = next, seen.insert(t).inserted {
            // A page that fails fails the reload (the banner says so), rather than swap a
            // list cut short at that page in for the whole one on screen.
            let (songs, after) = try await YTMClient.shared.continuePage(t)
            guard generation == loadGeneration else { return }
            guard !songs.isEmpty else { break }
            let taken: [Track] = capped(songs, have: c.tracks.count)
            c.tracks.append(contentsOf: taken)
            onSongs?(taken)
            next = after
        }
        guard generation == loadGeneration else { return }
        collection = c
        error = nil
        pendingToken = nil
    }

    /// Appends the pages from `token` on to the songs on screen. Cut short (the screen went
    /// away, which cancels its task), it keeps the token and carries on from there when the
    /// screen shows again.
    @MainActor private func appendPages(from token: String?, generation: Int) async {
        var next: String? = token
        var seen = Set<String>()
        pendingToken = nil
        loadingMore = next != nil
        defer {
            if generation == loadGeneration { loadingMore = false }
        }
        while let t = next, (collection?.tracks.count ?? pageCap) < pageCap, seen.insert(t).inserted {
            let page: ([Track], String?)?
            do {
                page = try await YTMClient.shared.playlistPage(t)
            } catch {
                // Only a cancellation gets here (`playlistPage` keeps other failures quiet).
                if generation == loadGeneration { pendingToken = t }
                return
            }
            guard generation == loadGeneration else { return }
            guard let (songs, after) = page, !songs.isEmpty else { return }
            let taken: [Track] = capped(songs, have: collection?.tracks.count ?? 0)
            collection?.tracks.append(contentsOf: taken)
            onSongs?(taken)
            next = after
        }
    }

    /// Carries on reading a list whose later pages were cut short.
    @MainActor private func resume(_ token: String) async {
        loadGeneration += 1
        let generation: Int = loadGeneration
        await appendPages(from: token, generation: generation)
    }

    /// As many of `songs` as fit under `pageCap` with `have` read already.
    private func capped(_ songs: [Track], have: Int) -> [Track] {
        let room: Int = max(0, pageCap - have)
        return songs.count > room ? Array(songs.prefix(room)) : songs
    }

    /// Pull to refresh. The fetch runs in its own task: a refresh's task is cancelled when the
    /// list redraws, which would otherwise throw the reload away halfway.
    private func refresh() async {
        await Task { await load() }.value
    }
}
