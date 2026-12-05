import SwiftUI

// The pieces of the Library tab, in the glass look of Home and the Search home: gradient
// tiles for the lists, a frosted card of the songs played lately, the sign-in card.

// MARK: Counts

/// How many playlists, albums and artists the library lists held when last opened, for the
/// tiles. Only what was already read: nothing is fetched for them. Forgotten on sign-out.
@MainActor
final class LibraryCounts: ObservableObject {
    static let shared = LibraryCounts()

    @Published private(set) var counts: [LibraryKind: Int] = [:]

    private init() {}

    func note(_ kind: LibraryKind, count: Int) {
        if counts[kind] == count { return }
        counts[kind] = count
    }

    func reset() {
        if counts.isEmpty { return }
        counts = [:]
    }
}

// MARK: Tiles

/// What a Library tile shows and where it goes.
struct LibraryTileItem: Identifiable {
    let id: String
    let title: String
    let icon: String
    let from: Color
    let to: Color
    let route: Route
    /// Library lists whose count may be known (playlists, albums, artists).
    var kind: LibraryKind? = nil
    /// The Downloads tile: its subtitle is the number of songs downloaded.
    var isDownloads = false
}

enum LibraryTileCatalog {
    private static func rgb(_ r: Double, _ g: Double, _ b: Double) -> Color {
        Color(red: r, green: g, blue: b)
    }

    private static func tile(_ kind: LibraryKind, _ from: Color, _ to: Color) -> LibraryTileItem {
        LibraryTileItem(id: "library-\(kind.title)", title: kind.title, icon: kind.icon,
                        from: from, to: to, route: Route.library(kind), kind: kind)
    }

    static let signedIn: [LibraryTileItem] = [
        tile(.likedSongs, rgb(0.93, 0.35, 0.52), rgb(0.60, 0.16, 0.40)),
        tile(.savedSongs, rgb(0.56, 0.42, 0.88), rgb(0.30, 0.24, 0.64)),
        tile(.playlists, rgb(0.30, 0.54, 0.92), rgb(0.16, 0.28, 0.66)),
        tile(.albums, rgb(0.96, 0.56, 0.26), rgb(0.74, 0.27, 0.22)),
        tile(.artists, rgb(0.20, 0.68, 0.70), rgb(0.11, 0.38, 0.54)),
        tile(.history, rgb(0.50, 0.54, 0.68), rgb(0.24, 0.27, 0.40)),
    ]

    static let downloads = LibraryTileItem(id: "library-downloads", title: "Downloads", icon: "arrow.down.circle.fill",
                                           from: rgb(0.30, 0.74, 0.50), to: rgb(0.11, 0.45, 0.38),
                                           route: Route.downloads, isDownloads: true)
}

/// Tiles two to a row; an odd last tile takes the whole row. Not lazy: a handful of tiles
/// is cheap, and a lazy grid would fade them in again when scrolled back.
struct LibraryTileGrid: View {
    let items: [LibraryTileItem]
    let baseDelay: Double

    private var rows: [[LibraryTileItem]] {
        stride(from: 0, to: items.count, by: 2).map { start in
            Array(items[start..<min(start + 2, items.count)])
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            ForEach(Array(rows.enumerated()), id: \.offset) { r, row in
                HStack(spacing: 12) {
                    ForEach(row) { item in
                        tile(item, wide: row.count == 1)
                    }
                }
                .fadeIn(delay: baseDelay + Double(min(r, 5)) * 0.05)
            }
        }
    }

    @ViewBuilder
    private func tile(_ item: LibraryTileItem, wide: Bool) -> some View {
        if item.isDownloads {
            LibraryDownloadsTile(item: item, wide: wide)
        } else if item.kind != nil {
            LibraryCountedTile(item: item, wide: wide)
        } else {
            LibraryTile(item: item, subtitle: nil, wide: wide)
        }
    }
}

/// A list tile with the count from when the list was last opened (playlists, albums, artists).
private struct LibraryCountedTile: View {
    let item: LibraryTileItem
    let wide: Bool
    @ObservedObject private var counts = LibraryCounts.shared

    private var subtitle: String? {
        guard let kind = item.kind, let n = counts.counts[kind] else { return nil }
        switch kind {
        case .playlists: return n == 1 ? "1 playlist" : "\(n) playlists"
        case .albums: return n == 1 ? "1 album" : "\(n) albums"
        case .artists: return n == 1 ? "1 artist" : "\(n) artists"
        case .likedSongs, .savedSongs, .history: return nil
        }
    }

    var body: some View {
        LibraryTile(item: item, subtitle: subtitle, wide: wide)
    }
}

/// The Downloads tile, with how many songs are downloaded (only this tile watches the store).
private struct LibraryDownloadsTile: View {
    let item: LibraryTileItem
    let wide: Bool
    @ObservedObject private var store = DownloadStore.shared

    private var subtitle: String {
        let n: Int = store.items.count
        if n == 0 { return "Offline" }
        return n == 1 ? "1 song" : "\(n) songs"
    }

    var body: some View {
        LibraryTile(item: item, subtitle: subtitle, wide: wide)
    }
}

/// A frosted gradient tile: a symbol badge at the top, the title and a short line at the
/// bottom, the symbol again large and faint in the corner. Opens its page.
struct LibraryTile: View {
    let item: LibraryTileItem
    let subtitle: String?
    var wide = false
    @Environment(\.colorScheme) private var scheme

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
    }

    private var gradient: LinearGradient {
        let top: Double = scheme == .light ? 0.92 : 0.78
        let bottom: Double = scheme == .light ? 0.85 : 0.6
        return LinearGradient(colors: [item.from.opacity(top), item.to.opacity(bottom)],
                              startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private var sheen: LinearGradient {
        LinearGradient(colors: [Color.white.opacity(0.16), Color.white.opacity(0)], startPoint: .top, endPoint: .center)
    }

    private var accessibilityText: String {
        if let subtitle { return "\(item.title), \(subtitle)" }
        return item.title
    }

    var body: some View {
        NavigationLink(value: item.route) { label }
            .buttonStyle(PressableStyle(scale: 0.95))
            .simultaneousGesture(TapGesture().onEnded { Haptics.selection() })
            .accessibilityLabel(accessibilityText)
    }

    private var label: some View {
        ZStack(alignment: .topLeading) {
            shape.fill(.ultraThinMaterial)
            shape.fill(gradient)
            shape.fill(sheen)
            bigSymbol
            content
        }
        .frame(maxWidth: .infinity)
        .frame(height: wide ? 84 : 104)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
        .shadow(color: item.to.opacity(0.28), radius: 8, x: 0, y: 4)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            badge
            Spacer(minLength: 6)
            Text(item.title)
                .font(.headline.weight(.bold))
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if let subtitle {
                Text(subtitle)
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
                    .foregroundColor(Color.white.opacity(0.78))
                    .lineLimit(1)
            }
        }
        .shadow(color: Color.black.opacity(0.18), radius: 2, y: 1)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var badge: some View {
        Image(systemName: item.icon)
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(.white)
            .frame(width: 30, height: 30)
            .background(Circle().fill(Color.white.opacity(0.2)))
            .accessibilityHidden(true)
    }

    private var bigSymbol: some View {
        Image(systemName: item.icon)
            .font(.system(size: 50, weight: .semibold))
            .foregroundColor(Color.white.opacity(0.16))
            .rotationEffect(.degrees(-14))
            .offset(x: 8, y: 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .padding(.trailing, 10)
            .padding(.bottom, 6)
            .accessibilityHidden(true)
    }
}

// MARK: Account

/// Signed out, or signed out by YouTube: a card with a badge, a title, a line and a button.
struct LibraryAccountCard: View {
    let icon: String
    let from: Color
    let to: Color
    let title: String
    let subtitle: String
    let buttonTitle: String
    let action: () -> Void

    var body: some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 14) {
                    badge
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title)
                            .font(.headline)
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
                Button(action: tap) {
                    Label(buttonTitle, systemImage: "person.crop.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(AccentButtonStyle())
            }
            .padding(16)
        }
    }

    private func tap() {
        Haptics.impact()
        action()
    }

    private var badge: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return Image(systemName: icon)
            .font(.system(size: 20, weight: .semibold))
            .foregroundColor(.white)
            .frame(width: 44, height: 44)
            .background(shape.fill(LinearGradient(colors: [from, to], startPoint: .topLeading, endPoint: .bottomTrailing)))
            .overlay(shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}

/// The quiet Sign out at the bottom of the page.
struct LibrarySignOutButton: View {
    let action: () -> Void

    var body: some View {
        Button(role: .destructive, action: action) {
            Text("Sign out")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(SettingsTint.destructive)
                .padding(.horizontal, 22)
                .frame(minHeight: 40)
                .background(Capsule().fill(Color.primary.opacity(0.07)))
        }
        .buttonStyle(PressableStyle(scale: 0.95))
        .frame(maxWidth: .infinity)
    }
}

// MARK: Recently played

/// The songs played lately in a glass card: the first few, the rest behind Show all. A tap
/// plays one with the list queued after it; "⋯" or a long press opens the song menu.
struct LibraryRecentCard: View {
    @EnvironmentObject var player: PlayerService
    @State private var expanded = false

    private static let collapsedCount = 8

    private var shown: [Track] {
        expanded ? player.recent : Array(player.recent.prefix(Self.collapsedCount))
    }

    private var hiddenCount: Int { max(0, player.recent.count - Self.collapsedCount) }

    var body: some View {
        SettingsCard {
            ForEach(Array(shown.enumerated()), id: \.offset) { i, track in
                if i > 0 { SettingsDivider(inset: 74) }
                LibraryRecentRow(track: track,
                                 highlighted: player.current?.id == track.id,
                                 action: { play(track) })
            }
            if hiddenCount > 0 {
                SettingsDivider(inset: 0)
                moreButton
            }
        }
    }

    private func play(_ track: Track) {
        Haptics.selection()
        player.play(track, in: player.recent)
    }

    private var moreButton: some View {
        Button {
            Haptics.selection()
            withAnimation(.easeInOut(duration: 0.25)) { expanded.toggle() }
        } label: {
            HStack(spacing: 6) {
                Text(expanded ? "Show less" : "Show all \(player.recent.count)")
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

/// One song of Recently played: cover, title, artist and length; "⋯" beside it.
struct LibraryRecentRow: View {
    let track: Track
    let highlighted: Bool
    let action: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button(action: action) {
                TrackRow(track: track, highlighted: highlighted)
                    .foregroundStyle(.primary)
                    .padding(.leading, 14)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(SettingsRowButtonStyle())
            .songMenu(track)
            SongMoreButton(track: track)
                .padding(.trailing, 6)
        }
    }
}

/// Nothing played yet.
struct LibraryRecentEmptyCard: View {
    var body: some View {
        SettingsCard {
            HStack(spacing: 12) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.secondary)
                    .frame(width: 30, height: 30)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.09)))
                    .accessibilityHidden(true)
                Text("Nothing played yet")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
        .accessibilityElement(children: .combine)
    }
}
