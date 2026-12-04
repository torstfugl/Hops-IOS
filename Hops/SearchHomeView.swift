import SwiftUI

/// The Search tab before anything is typed, in the look of Home, Library and Settings: the
/// recent searches in a frosted card, the songs played lately, shelves from the saved Home
/// feed (new releases, charts) when it has them, and colourful mood and genre tiles that
/// search for what they say. Everything a tile or row does goes through the search the
/// page already has (`onSearch`), so results, history and the filter chips work as for a
/// typed search.
struct SearchHomeView: View {
    let recents: [String]
    /// Searches for the words (and adds them to the recent searches).
    let onSearch: (String) -> Void
    /// Puts the words in the field, to change them before searching.
    let onEdit: (String) -> Void
    let onRemove: (String) -> Void
    let onClear: () -> Void

    @EnvironmentObject var player: PlayerService
    @EnvironmentObject var auth: AuthService
    @EnvironmentObject var ui: UIState
    /// Bumped by a tap on Search in the tab bar while this page is in front: back to the top.
    @Environment(\.scrollToTopTick) private var scrollToTopTick
    /// Shelves from the Home feed saved on disk (kept between visits, so they don't pop in).
    @State private var featured: [Shelf] = SearchHomeFeatured.remembered

    private static let topID = "search-home-top"

    private struct FeaturedKey: Equatable {
        let epoch: Int
        let onTab: Bool
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                sections
            }
            .scrollDismissesKeyboard(.immediately)
            .onChange(of: scrollToTopTick) { _ in
                withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(Self.topID, anchor: .top) }
            }
        }
        // Read again on each visit to the tab too: the Search layer stays alive from launch,
        // before Home has saved the fresh feed.
        .task(id: FeaturedKey(epoch: auth.epoch, onTab: ui.tab == .search)) { await loadFeatured() }
    }

    private var sections: some View {
        VStack(alignment: .leading, spacing: 30) {
            Color.clear.frame(height: 1).id(Self.topID).accessibilityHidden(true)
            recentsSection
                .padding(.horizontal, 16)
                .fadeIn(delay: 0)
            if !player.recent.isEmpty {
                SearchListenAgainShelf()
                    .fadeIn(delay: 0.06)
            }
            browseSection(title: "Moods & moments",
                          subtitle: "Find something for right now",
                          items: SearchBrowseCatalog.moods,
                          delay: 0.12)
            // By place, not by id: a shelf read back from disk gets a new id every time, and the
            // shelves shown from memory shouldn't fade in again when the read lands.
            ForEach(Array(featured.enumerated()), id: \.offset) { _, shelf in
                ShelfView(shelf: shelf)
                    .fadeIn(delay: 0.18)
            }
            browseSection(title: "Genres",
                          subtitle: nil,
                          items: SearchBrowseCatalog.genres,
                          delay: 0.2)
        }
        .padding(.top, 2)
        .padding(.bottom, 24)
    }

    // MARK: Recent searches

    @ViewBuilder private var recentsSection: some View {
        if recents.isEmpty {
            SearchHomeIntroCard()
        } else {
            VStack(alignment: .leading, spacing: 10) {
                SearchHomeHeader(title: "Recent searches", actionTitle: "Clear", action: clear)
                SearchRecentsCard(recents: recents,
                                  onSearch: onSearch,
                                  onEdit: onEdit,
                                  onRemove: remove)
            }
        }
    }

    private func clear() {
        Haptics.impact()
        withAnimation(.easeInOut(duration: 0.25)) { onClear() }
    }

    private func remove(_ term: String) {
        Haptics.selection()
        withAnimation(.easeInOut(duration: 0.25)) { onRemove(term) }
    }

    // MARK: Browse

    private func browseSection(title: String, subtitle: String?, items: [SearchBrowseItem], delay: Double) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SearchHomeHeader(title: title, subtitle: subtitle)
                .fadeIn(delay: delay)
            SearchBrowseGrid(items: items, baseDelay: delay, onPick: pick)
        }
        .padding(.horizontal, 16)
    }

    private func pick(_ item: SearchBrowseItem) {
        Haptics.impact()
        onSearch(item.query)
    }

    // MARK: From the Home feed

    private func loadFeatured() async {
        let page: HomePage? = await HomeCache.load(signedIn: auth.signedIn)
        guard !Task.isCancelled else { return }
        let picked: [Shelf] = SearchHomeFeatured.pick(page)
        SearchHomeFeatured.remembered = picked
        featured = picked
    }
}

/// Which shelves of the saved Home feed are worth showing on the search home: new releases,
/// charts and what is trending, when the feed has them (it varies by account and region).
enum SearchHomeFeatured {
    /// The last pick, so the search home shows it at once when it comes back. Only read and
    /// written by the search home, on the main thread.
    static var remembered: [Shelf] = []

    private static let keywords: [String] = [
        "new release", "new music", "trending", "chart", "top songs", "top music videos", "hits", "fresh",
    ]

    static func pick(_ page: HomePage?) -> [Shelf] {
        guard let page else { return [] }
        var found: [Shelf] = []
        for shelf in page.shelves {
            if shelf.cards.isEmpty && shelf.songs.isEmpty { continue }
            let title: String = shelf.title.lowercased()
            let matches: Bool = keywords.contains { title.contains($0) }
            if matches { found.append(shelf) }
            if found.count == 2 { break }
        }
        return found
    }
}

// MARK: - Pieces

/// A section title, with an optional line under it and a button at the end.
struct SearchHomeHeader: View {
    let title: String
    var subtitle: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .lastTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            }
            Spacer(minLength: 8)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderless)
            }
        }
    }
}

/// The search box's frosted glass, as the cards: a solid fill in light mode (the page behind
/// is near white), with a brighter edge while the field is in use.
struct SearchFieldGlass: View {
    let focused: Bool
    @Environment(\.colorScheme) private var scheme

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
    }

    private var edge: Color {
        if focused { return Color.accentColor.opacity(0.55) }
        return Color.primary.opacity(scheme == .light ? 0.12 : 0.1)
    }

    var body: some View {
        ZStack {
            if scheme == .light {
                shape.fill(Color(.secondarySystemBackground))
            } else {
                shape.fill(.ultraThinMaterial)
            }
            shape.strokeBorder(edge, lineWidth: focused ? 1.5 : 1)
        }
        .animation(.easeInOut(duration: 0.2), value: focused)
    }
}

/// No recent searches yet: a card that says what Search does, so the top of the page isn't bare.
struct SearchHomeIntroCard: View {
    var body: some View {
        SettingsCard {
            HStack(alignment: .center, spacing: 14) {
                badge
                VStack(alignment: .leading, spacing: 3) {
                    Text("Search YouTube Music")
                        .font(.headline)
                    Text("Songs, albums, artists and playlists. Or start from a mood or genre below. Your recent searches will show up here.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(16)
        }
        .accessibilityElement(children: .combine)
    }

    private var badge: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return Image(systemName: "magnifyingglass")
            .font(.system(size: 20, weight: .semibold))
            .foregroundColor(.white)
            .frame(width: 44, height: 44)
            .background(shape.fill(LinearGradient(colors: [SearchBrowseCatalog.rgb(0.55, 0.40, 0.85), SearchBrowseCatalog.rgb(0.30, 0.45, 0.90)],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing)))
            .overlay(shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}

// MARK: - Recent searches

/// The recent searches in a glass card: the first few, the rest behind Show all.
struct SearchRecentsCard: View {
    let recents: [String]
    let onSearch: (String) -> Void
    let onEdit: (String) -> Void
    let onRemove: (String) -> Void
    @State private var expanded = false

    private static let collapsedCount = 5

    private var shown: [String] {
        expanded ? recents : Array(recents.prefix(Self.collapsedCount))
    }

    private var hiddenCount: Int { max(0, recents.count - Self.collapsedCount) }

    var body: some View {
        SettingsCard {
            ForEach(Array(shown.enumerated()), id: \.element) { i, term in
                if i > 0 { SettingsDivider(inset: 56) }
                SearchRecentRow(term: term,
                                onSearch: { onSearch(term) },
                                onEdit: { onEdit(term) },
                                onRemove: { onRemove(term) })
                    .transition(.opacity)
            }
            if hiddenCount > 0 {
                SettingsDivider(inset: 0)
                moreButton
            }
        }
    }

    private var moreButton: some View {
        Button {
            Haptics.selection()
            withAnimation(.easeInOut(duration: 0.25)) { expanded.toggle() }
        } label: {
            HStack(spacing: 6) {
                Text(expanded ? "Show less" : "Show all \(recents.count)")
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(.caption.weight(.semibold))
            }
            .font(.subheadline.weight(.semibold))
            .foregroundColor(.secondary)
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(SettingsRowButtonStyle())
    }
}

/// One recent search: a tap searches it again; the arrow puts it in the field to change it;
/// the cross (or Remove in the long-press menu) forgets it.
struct SearchRecentRow: View {
    let term: String
    let onSearch: () -> Void
    let onEdit: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onSearch) { mainLabel }
                .buttonStyle(SettingsRowButtonStyle())
                .accessibilityLabel(term)
                .accessibilityHint("Searches again")
            trailingButton(icon: "arrow.up.left", label: "Edit “\(term)”", action: onEdit)
            trailingButton(icon: "xmark", label: "Remove “\(term)”", action: onRemove)
                .padding(.trailing, 6)
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button(action: onSearch) { Label("Search", systemImage: "magnifyingglass") }
            Button(action: onEdit) { Label("Edit search", systemImage: "pencil") }
            Button(role: .destructive, action: onRemove) { Label("Remove", systemImage: "trash") }
        }
    }

    private var mainLabel: some View {
        HStack(spacing: 12) {
            chip
            Text(term)
                .foregroundColor(.primary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.leading, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var chip: some View {
        Image(systemName: "clock.arrow.circlepath")
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(.secondary)
            .frame(width: 30, height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.09)))
            .accessibilityHidden(true)
    }

    private func trailingButton(icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.secondary)
                .frame(width: 36, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.85))
        .accessibilityLabel(label)
    }
}

// MARK: - Listen again

/// The songs played lately (Library's Recently played), as covers side by side: a tap plays
/// one, the rest of the list queued after it; a long press opens the song menu.
struct SearchListenAgainShelf: View {
    @EnvironmentObject var player: PlayerService

    private var tracks: [Track] { Array(player.recent.prefix(15)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SearchHomeHeader(title: "Listen again", subtitle: "Played lately on this iPhone")
                .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(Array(tracks.enumerated()), id: \.offset) { _, track in
                        SearchRecentPlayCard(track: track,
                                             playing: player.current?.id == track.id,
                                             animating: player.isPlaying,
                                             action: { play(track) })
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func play(_ track: Track) {
        Haptics.impact()
        player.play(track, in: player.recent)
    }
}

struct SearchRecentPlayCard: View {
    let track: Track
    let playing: Bool
    let animating: Bool
    let action: () -> Void
    private let side: CGFloat = 128

    var body: some View {
        Button(action: action) { label }
            .buttonStyle(PressableStyle())
            .songMenu(track)
            .accessibilityLabel("\(track.title), \(track.artist)")
            .accessibilityHint("Plays the song")
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 6) {
            cover
            Text(track.title)
                .font(.subheadline.weight(.medium))
                .foregroundColor(playing ? Color.accentColor : Color.primary)
                .lineLimit(1)
            Text(track.artist)
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
        .frame(width: side, alignment: .topLeading)
    }

    private var cover: some View {
        Artwork(url: track.thumbnail, pixels: 400)
            .frame(width: side, height: side)
            .overlay {
                if playing {
                    ZStack {
                        Color.black.opacity(0.45)
                        PlayingBars(animating: animating)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
    }
}

// MARK: - Moods and genres

/// A mood or genre tile: what it searches for, and how it looks.
struct SearchBrowseItem: Identifiable {
    let title: String
    let query: String
    let icon: String
    let from: Color
    let to: Color

    var id: String { title }
}

/// The tiles. Static on purpose: YouTube Music's own Moods & genres page opens category pages
/// this app has no page for, so a tile runs a search for its words instead.
enum SearchBrowseCatalog {
    static func rgb(_ r: Double, _ g: Double, _ b: Double) -> Color {
        Color(red: r, green: g, blue: b)
    }

    private static func item(_ title: String, _ icon: String, _ from: Color, _ to: Color, query: String? = nil) -> SearchBrowseItem {
        SearchBrowseItem(title: title, query: query ?? title, icon: icon, from: from, to: to)
    }

    static let moods: [SearchBrowseItem] = [
        item("Chill", "leaf.fill", rgb(0.20, 0.72, 0.75), rgb(0.18, 0.36, 0.75)),
        item("Workout", "figure.run", rgb(1.00, 0.40, 0.25), rgb(0.85, 0.13, 0.30)),
        item("Focus", "brain.head.profile", rgb(0.42, 0.48, 0.95), rgb(0.25, 0.22, 0.65)),
        item("Party", "sparkles", rgb(0.98, 0.35, 0.70), rgb(0.62, 0.22, 0.90)),
        item("Sleep", "moon.zzz.fill", rgb(0.30, 0.30, 0.62), rgb(0.12, 0.13, 0.35)),
        item("Happy", "sun.max.fill", rgb(1.00, 0.76, 0.20), rgb(1.00, 0.48, 0.20)),
        item("Sad", "cloud.rain.fill", rgb(0.40, 0.55, 0.75), rgb(0.22, 0.30, 0.48)),
        item("Romance", "heart.fill", rgb(1.00, 0.42, 0.52), rgb(0.78, 0.16, 0.38)),
        item("Commute", "car.fill", rgb(0.35, 0.75, 0.55), rgb(0.15, 0.50, 0.45)),
        item("Energise", "bolt.fill", rgb(1.00, 0.62, 0.10), rgb(0.95, 0.30, 0.12)),
    ]

    static let genres: [SearchBrowseItem] = [
        item("Pop", "star.fill", rgb(1.00, 0.45, 0.75), rgb(0.95, 0.30, 0.45)),
        item("Hip-hop", "music.mic", rgb(0.95, 0.68, 0.25), rgb(0.60, 0.35, 0.15), query: "Hip hop"),
        item("Rock", "guitars.fill", rgb(0.85, 0.20, 0.20), rgb(0.40, 0.08, 0.10)),
        item("R&B", "headphones", rgb(0.62, 0.35, 0.85), rgb(0.35, 0.18, 0.55)),
        item("Electronic", "waveform", rgb(0.15, 0.80, 0.90), rgb(0.35, 0.25, 0.95)),
        item("Latin", "flame.fill", rgb(1.00, 0.55, 0.25), rgb(0.90, 0.20, 0.45)),
        item("Country", "sunset.fill", rgb(0.85, 0.65, 0.35), rgb(0.55, 0.38, 0.20)),
        item("Metal", "bolt.horizontal.fill", rgb(0.45, 0.47, 0.52), rgb(0.15, 0.16, 0.20)),
        item("Classical", "pianokeys", rgb(0.80, 0.70, 0.50), rgb(0.45, 0.35, 0.30)),
        item("Jazz", "music.quarternote.3", rgb(0.20, 0.55, 0.85), rgb(0.10, 0.25, 0.50)),
    ]
}

/// Tiles two to a row. Not lazy: twenty tiles are cheap, and a lazy grid would rebuild (and
/// fade in again) the ones scrolled out of sight.
struct SearchBrowseGrid: View {
    let items: [SearchBrowseItem]
    let baseDelay: Double
    let onPick: (SearchBrowseItem) -> Void

    private var rows: [[SearchBrowseItem]] {
        stride(from: 0, to: items.count, by: 2).map { start in
            Array(items[start..<min(start + 2, items.count)])
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            ForEach(Array(rows.enumerated()), id: \.offset) { r, row in
                HStack(spacing: 12) {
                    ForEach(row) { item in
                        SearchBrowseTile(item: item, action: { onPick(item) })
                    }
                    if row.count < 2 {
                        Color.clear.frame(maxWidth: .infinity)
                    }
                }
                .fadeIn(delay: baseDelay + Double(min(r, 5)) * 0.05)
            }
        }
    }
}

/// A gradient tile with the name in the corner and its symbol, large and tilted, at the
/// bottom right. Pressing it shrinks it a little; a tap searches for it.
struct SearchBrowseTile: View {
    let item: SearchBrowseItem
    let action: () -> Void

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
    }

    private var gradient: LinearGradient {
        LinearGradient(colors: [item.from, item.to], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private var sheen: LinearGradient {
        LinearGradient(colors: [Color.white.opacity(0.18), Color.white.opacity(0)], startPoint: .top, endPoint: .center)
    }

    var body: some View {
        Button(action: action) { label }
            .buttonStyle(PressableStyle(scale: 0.95))
            .accessibilityLabel(item.title)
            .accessibilityHint("Searches for \(item.title)")
    }

    private var label: some View {
        ZStack(alignment: .topLeading) {
            shape.fill(gradient)
            shape.fill(sheen)
            symbol
            Text(item.title)
                .font(.headline.weight(.bold))
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .shadow(color: Color.black.opacity(0.2), radius: 2, y: 1)
                .padding(.horizontal, 14)
                .padding(.top, 12)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 86)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
        .shadow(color: item.to.opacity(0.3), radius: 8, x: 0, y: 4)
    }

    private var symbol: some View {
        Image(systemName: item.icon)
            .font(.system(size: 42, weight: .semibold))
            .foregroundColor(Color.white.opacity(0.32))
            .rotationEffect(.degrees(-14))
            .offset(x: 6, y: 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .padding(.trailing, 10)
            .padding(.bottom, 6)
            .accessibilityHidden(true)
    }
}
