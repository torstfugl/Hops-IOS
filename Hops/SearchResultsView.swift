import SwiftUI

// MARK: State

/// A filtered search shown in full: its rows, a page at a time as the end of the list comes
/// near (the desktop's Show all), each song or page listed once.
struct FilteredSearch {
    var query: String
    var filter: SearchFilter
    var rows: [SearchRow] = []
    var keys: Set<String> = []
    var continuation: String?
    var correction: SearchCorrection?
    /// The next page is on its way.
    var loadingMore = false
    /// The next page failed to load: said at the end of the list, with a retry.
    var moreFailed: String?

    init(query: String, filter: SearchFilter, page: SearchPage) {
        self.query = query
        self.filter = filter
        self.correction = page.correction
        append(page)
    }

    /// Adds the page's rows not listed yet, and takes its token for the next one. Returns
    /// how many rows were new.
    @discardableResult
    mutating func append(_ page: SearchPage) -> Int {
        let before: String? = continuation
        var added = 0
        for row in page.rows {
            // Community playlists only, should that answer carry another kind of row too.
            if filter == .community {
                guard let card = row.card, case .route(.playlist) = card.kind else { continue }
            }
            if keys.insert(row.key).inserted {
                rows.append(row)
                added += 1
            }
        }
        // A token that leads back to the page just read ends the list.
        if let next = page.continuation, next != before {
            continuation = next
        } else {
            continuation = nil
        }
        return added
    }

    /// The songs listed, in order: what a tap on one of them queues.
    var tracks: [Track] { rows.compactMap { $0.track } }
}

// MARK: Rows

/// A song of a search: it plays when tapped, with `queue` (the list it is in) queued around
/// it; its "⋯" (a button of its own: both are borderless, so a List row doesn't hand one's
/// tap to the other) opens the song menu, and a swipe gives the song's quick actions.
struct SearchSongRow: View {
    let track: Track
    let queue: [Track]
    @EnvironmentObject var player: PlayerService

    var body: some View {
        HStack(spacing: 4) {
            Button { play() } label: {
                TrackRow(track: track, highlighted: player.current?.id == track.id)
                    .foregroundStyle(.primary)
            }
            .buttonStyle(.borderless)
            SongMoreButton(track: track)
        }
        .songRowActions(track)
    }

    private func play() {
        // The song itself must be in the queue, or the player would start another one.
        if queue.contains(track) {
            player.play(track, in: queue)
        } else {
            player.play(track, in: [track] + queue.filter { $0.id != track.id })
        }
    }
}

/// A row of a search: a song, or an album, artist or playlist that opens its page.
struct SearchRowView: View {
    let row: SearchRow
    let queue: [Track]

    var body: some View {
        switch row {
        case .track(let t):
            SearchSongRow(track: t, queue: queue)
        case .card(let c):
            switch c.kind {
            case .route(let r):
                NavigationLink(value: r) { CardRow(card: c) }
            case .song(let t):
                SearchSongRow(track: t, queue: queue)
            }
        }
    }
}

/// A section's title, with its Play and See all buttons.
struct SearchSectionHeader: View {
    let title: String
    var play: (() -> Void)?
    var seeAll: (() -> Void)?

    var body: some View {
        HStack(spacing: 14) {
            Text(title)
                .font(.title3.bold())
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if let play {
                Button(action: play) {
                    Image(systemName: "play.fill").font(.subheadline)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Play \(title)")
            }
            if let seeAll {
                Button("See all", action: seeAll)
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderless)
                    .accessibilityLabel("See all \(title)")
            }
        }
        .padding(.top, 18)
        .padding(.bottom, 2)
        .listRowSeparator(.hidden)
    }
}

/// Albums, artists or playlists side by side, scrolling sideways.
struct SearchCarousel: View {
    let cards: [Card]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(cards, id: \.self) { card in
                    CardView(card: card)
                }
            }
            .padding(.horizontal, 16)
        }
        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0))
        .listRowSeparator(.hidden)
    }
}

/// "Showing results for …" (what was searched), or "Did you mean …" (a tap searches for it).
struct SearchCorrectionRow: View {
    let correction: SearchCorrection
    let onSearch: (String) -> Void

    var body: some View {
        Group {
            if correction.applied {
                line(lead: "Showing results for")
            } else {
                Button { onSearch(correction.query) } label: { line(lead: "Did you mean") }
                    .buttonStyle(.borderless)
            }
        }
        .listRowSeparator(.hidden)
    }

    private func line(lead: String) -> some View {
        HStack(spacing: 4) {
            Text(lead).foregroundStyle(.secondary)
            Text(correction.query).fontWeight(.semibold).foregroundStyle(Color.accentColor)
            Spacer(minLength: 0)
        }
        .font(.subheadline)
        .lineLimit(1)
    }
}

/// An invisible first row, for the tab bar's scroll back to the top.
struct SearchTopAnchor: View {
    static let id = "search-top"

    var body: some View {
        Color.clear
            .frame(height: 1)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .accessibilityHidden(true)
    }
}

/// The top result: bigger than the rows under it. A song plays (the songs found queued after
/// it); an artist, album or playlist opens its page.
struct SearchTopCard: View {
    let row: SearchRow
    let queue: [Track]
    @EnvironmentObject var player: PlayerService

    var body: some View {
        switch row {
        case .track(let t):
            songCard(t)
        case .card(let c):
            switch c.kind {
            case .route(let r):
                NavigationLink(value: r) {
                    label(title: c.title, subtitle: subtitle(c, r), thumbnail: c.thumbnail, round: c.round, playing: false)
                }
            case .song(let t):
                songCard(t)
            }
        }
    }

    private func songCard(_ t: Track) -> some View {
        let playing: Bool = player.current?.id == t.id
        return HStack(spacing: 4) {
            Button { play(t) } label: {
                label(title: t.title, subtitle: songSubtitle(t), thumbnail: t.thumbnail, round: false, playing: playing)
            }
            .buttonStyle(.borderless)
            SongMoreButton(track: t)
        }
        .songRowActions(t)
    }

    private func play(_ t: Track) {
        let rest: [Track] = queue.filter { $0.id != t.id }
        player.play(t, in: [t] + rest)
    }

    private func songSubtitle(_ t: Track) -> String {
        let parts: [String] = ["Song", t.artist].filter { !$0.isEmpty }
        return parts.joined(separator: " • ")
    }

    /// The card's line, led by what it is (its subtitle may say so already).
    private func subtitle(_ c: Card, _ r: Route) -> String {
        var kind = ""
        switch r {
        case .artist: kind = "Artist"
        case .album: kind = "Album"
        case .playlist: kind = "Playlist"
        case .library, .downloads: kind = ""
        }
        let first: String = c.subtitle.components(separatedBy: " • ").first ?? ""
        let named: Bool = first == kind || first == "Single" || first == "EP" || first == "Album"
        if kind.isEmpty || named { return c.subtitle }
        if c.subtitle.isEmpty { return kind }
        return kind + " • " + c.subtitle
    }

    private func label(title: String, subtitle: String, thumbnail: URL?, round: Bool, playing: Bool) -> some View {
        HStack(spacing: 14) {
            Artwork(url: thumbnail, pixels: 300)
                .frame(width: 84, height: 84)
                .clipShape(RoundedRectangle(cornerRadius: round ? 42 : 8))
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.title3.bold())
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(playing ? Color.accentColor : Color.primary)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

// MARK: All results

/// An unfiltered search, laid out as the desktop's search page: the top result (and what its
/// card lists), Songs, Artists, Albums, Singles & EPs, Videos, more songs, then featured and
/// community playlists. Every section's See all opens its filter in full.
struct SearchOverviewList: View {
    let results: SearchResults
    let onSeeAll: (SearchFilter) -> Void
    let onSearch: (String) -> Void
    let onRefresh: () async -> Void
    @EnvironmentObject var player: PlayerService
    /// Bumped by a tap on Search in the tab bar while this page is in front: back to the top.
    @Environment(\.scrollToTopTick) private var scrollToTopTick

    /// Songs shown on the page before More songs.
    private static let firstSongs = 4
    /// Videos shown on the page (See all has the rest).
    private static let videosShown = 4

    var body: some View {
        ScrollViewReader { proxy in
            list
                .onChange(of: scrollToTopTick) { _ in
                    withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(SearchTopAnchor.id, anchor: .top) }
                }
        }
    }

    private var list: some View {
        List {
            SearchTopAnchor().id(SearchTopAnchor.id)
            if let c = results.correction {
                SearchCorrectionRow(correction: c, onSearch: onSearch)
            }
            // Groups of at most ten (a view builder's limit before iOS 17); a List lists a
            // Group's views as rows of its own.
            Group {
                topSection
                songsSection
                cardSection("Artists", artists, .artists)
                cardSection("Albums", albums, .albums)
                cardSection("Singles & EPs", singles, .albums)
            }
            Group {
                videosSection
                moreSongsSection
                cardSection("Featured playlists", results.playlists.cards, .playlists)
                cardSection("Community playlists", results.community.cards, .community)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .refreshable { await onRefresh() }
    }

    // MARK: Pieces

    private var topTrack: Track? { results.top?.track }
    private var allSongs: [Track] { results.songs.tracks }
    /// The songs found, the top result left out (it shows above them).
    private var listedSongs: [Track] {
        guard let id = topTrack?.id else { return allSongs }
        return allSongs.filter { $0.id != id }
    }
    private var videos: [Track] { results.videos.tracks }
    private var artists: [Card] {
        let cards: [Card] = results.artists.cards
        guard case .card(let top)? = results.top else { return cards }
        return cards.filter { $0.kind != top.kind }
    }
    private var albums: [Card] { results.albums.cards.filter { !SearchResults.isSingle($0) } }
    private var singles: [Card] { results.albums.cards.filter { SearchResults.isSingle($0) } }

    /// What a tap on a song of the page queues: the songs found (the top one first, when it
    /// is a song).
    private var songQueue: [Track] {
        guard let t = topTrack else { return allSongs }
        return [t] + allSongs.filter { $0.id != t.id }
    }

    private var relatedTracks: [Track] { results.related.compactMap { $0.track } }

    @ViewBuilder private var topSection: some View {
        if let top = results.top {
            SearchSectionHeader(title: "Top result")
            SearchTopCard(row: top, queue: songQueue)
            ForEach(Array(results.related.prefix(4)), id: \.key) { row in
                SearchRowView(row: row, queue: relatedTracks)
            }
        }
    }

    private func seeAll(_ filter: SearchFilter) -> () -> Void {
        let open: (SearchFilter) -> Void = onSeeAll
        return { open(filter) }
    }

    @ViewBuilder private var songsSection: some View {
        let shown: [Track] = Array(listedSongs.prefix(Self.firstSongs))
        if !shown.isEmpty {
            SearchSectionHeader(title: "Songs", play: { playSongs() }, seeAll: seeAll(.songs))
            ForEach(shown) { t in
                SearchSongRow(track: t, queue: songQueue)
            }
        }
    }

    @ViewBuilder private var moreSongsSection: some View {
        let more: [Track] = Array(listedSongs.dropFirst(Self.firstSongs))
        if !more.isEmpty {
            SearchSectionHeader(title: "More songs", seeAll: seeAll(.songs))
            ForEach(more) { t in
                SearchSongRow(track: t, queue: songQueue)
            }
        }
    }

    @ViewBuilder private var videosSection: some View {
        let shown: [Track] = Array(videos.prefix(Self.videosShown))
        if !shown.isEmpty {
            SearchSectionHeader(title: "Videos", seeAll: seeAll(.videos))
            ForEach(shown) { t in
                SearchSongRow(track: t, queue: videos)
            }
        }
    }

    @ViewBuilder private func cardSection(_ title: String, _ cards: [Card], _ filter: SearchFilter) -> some View {
        if !cards.isEmpty {
            SearchSectionHeader(title: title, seeAll: seeAll(filter))
            SearchCarousel(cards: cards)
        }
    }

    private func playSongs() {
        let queue: [Track] = songQueue
        guard !queue.isEmpty else { return }
        player.playCollection(queue, shuffled: false)
        Haptics.impact()
    }
}

// MARK: One filter

/// A filter's results in full, the next page loading as the end of the list comes near.
struct SearchFilteredList: View {
    let search: FilteredSearch
    let onLoadMore: () -> Void
    let onRetryMore: () -> Void
    let onSearch: (String) -> Void
    let onRefresh: () async -> Void
    @EnvironmentObject var player: PlayerService
    /// Bumped by a tap on Search in the tab bar while this page is in front: back to the top.
    @Environment(\.scrollToTopTick) private var scrollToTopTick

    /// The next page is asked for once a row this close to the end shows.
    private static let lookahead = 6

    var body: some View {
        ScrollViewReader { proxy in
            list
                .onChange(of: scrollToTopTick) { _ in
                    withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(SearchTopAnchor.id, anchor: .top) }
                }
        }
    }

    private var list: some View {
        List {
            SearchTopAnchor().id(SearchTopAnchor.id)
            if let c = search.correction {
                SearchCorrectionRow(correction: c, onSearch: onSearch)
            }
            playButtons
            rowsContent
            footer
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .refreshable { await onRefresh() }
    }

    @ViewBuilder private var playButtons: some View {
        let tracks: [Track] = search.tracks
        if search.filter.isSongs && !tracks.isEmpty {
            HStack(spacing: 12) {
                Button { play(tracks, shuffled: false) } label: {
                    Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(AccentButtonStyle())
                Button { play(tracks, shuffled: true) } label: {
                    Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .padding(.vertical, 6)
            .listRowSeparator(.hidden)
        }
    }

    private var rowsContent: some View {
        let tracks: [Track] = search.tracks
        let count: Int = search.rows.count
        return ForEach(Array(search.rows.enumerated()), id: \.element.key) { index, row in
            SearchRowView(row: row, queue: tracks)
                .onAppear {
                    if index >= count - Self.lookahead { onLoadMore() }
                }
        }
    }

    @ViewBuilder private var footer: some View {
        if search.continuation != nil {
            if let message = search.moreFailed {
                VStack(spacing: 8) {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Try again", action: onRetryMore)
                        .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .listRowSeparator(.hidden)
            } else {
                // A new spinner for each page: one reused in a List can stop turning.
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                    .id(search.rows.count)
                    .listRowSeparator(.hidden)
                    .onAppear { onLoadMore() }
                    .accessibilityLabel("Loading more results")
            }
        }
    }

    private func play(_ tracks: [Track], shuffled: Bool) {
        player.playCollection(tracks, shuffled: shuffled)
        Haptics.impact()
    }
}
