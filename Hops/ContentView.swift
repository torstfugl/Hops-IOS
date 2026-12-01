import SwiftUI

enum AppTab: CaseIterable {
    case home, search, library, settings

    var title: String {
        switch self {
        case .home: return "Home"
        case .search: return "Search"
        case .library: return "Library"
        case .settings: return "Settings"
        }
    }

    var icon: String {
        switch self {
        case .home: return "house.fill"
        case .search: return "magnifyingglass"
        case .library: return "music.note.list"
        case .settings: return "gearshape.fill"
        }
    }
}

/// Four tabs that cross-fade into each other. The mini player sits above the tab bar on
/// every page, and any album, playlist or artist opens as a page with a back button.
struct ContentView: View {
    @EnvironmentObject var player: PlayerService
    @EnvironmentObject var auth: AuthService
    @State private var tab: AppTab = .home

    var body: some View {
        ZStack {
            layer(.home) { HomeView() }
            layer(.search) { SearchView() }
            layer(.library) { LibraryView() }
            layer(.settings) { SettingsView() }
        }
        .animation(.easeInOut(duration: 0.25), value: tab)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                MiniPlayer()
                TabBar(selection: $tab)
            }
        }
        .sheet(isPresented: $player.showNowPlaying) {
            NowPlayingView().environmentObject(player)
        }
        .sheet(isPresented: $auth.showSignIn) {
            SignInView().environmentObject(auth)
        }
    }

    private func layer<Content: View>(_ t: AppTab, @ViewBuilder _ content: () -> Content) -> some View {
        content()
            .opacity(tab == t ? 1 : 0)
            .allowsHitTesting(tab == t)
            .accessibilityHidden(tab != t)
    }
}

struct TabBar: View {
    @Binding var selection: AppTab

    var body: some View {
        HStack(spacing: 0) {
            ForEach(AppTab.allCases, id: \.self) { t in
                Button { selection = t } label: {
                    VStack(spacing: 3) {
                        Image(systemName: t.icon).font(.system(size: 20))
                        Text(t.title).font(.caption2)
                    }
                    .frame(maxWidth: .infinity)
                    .foregroundColor(selection == t ? .accentColor : .secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 8).padding(.bottom, 4)
        .background(.bar, ignoresSafeAreaEdges: .bottom)
    }
}

/// Where an album, playlist or artist link leads.
struct RouteView: View {
    let route: Route

    var body: some View {
        switch route {
        case .album(let id): CollectionView(id: id, isAlbum: true)
        case .playlist(let id): CollectionView(id: id, isAlbum: false)
        case .artist(let id): ArtistView(id: id)
        case .library(let kind): LibraryListView(kind: kind)
        }
    }
}

// MARK: Shared pieces

struct Artwork: View {
    let url: URL?
    var body: some View {
        AsyncImage(url: url, transaction: Transaction(animation: .easeIn(duration: 0.25))) { phase in
            switch phase {
            case .success(let image): image.resizable().aspectRatio(contentMode: .fill).transition(.opacity)
            default: Rectangle().fill(.quaternary).overlay(Image(systemName: "music.note").foregroundStyle(.secondary))
            }
        }
    }
}

struct TrackRow: View {
    let track: Track
    var highlighted = false
    var number: Int?

    var body: some View {
        HStack(spacing: 12) {
            if let number {
                Text("\(number)").font(.subheadline).monospacedDigit().foregroundStyle(.secondary).frame(width: 24)
            } else {
                Artwork(url: track.thumbnail).frame(width: 48, height: 48).clipShape(RoundedRectangle(cornerRadius: 6))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title).lineLimit(1).foregroundStyle(highlighted ? Color.accentColor : Color.primary)
                Text(number == nil ? track.subtitle : track.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if let d = track.duration { Text(formatTime(d)).font(.caption).monospacedDigit().foregroundStyle(.secondary) }
        }
        .contentShape(Rectangle())
    }
}

/// A row for an album, artist or playlist in search results.
struct CardRow: View {
    let card: Card
    var body: some View {
        HStack(spacing: 12) {
            Artwork(url: card.thumbnail)
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: card.round ? 28 : 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(card.title).lineLimit(1)
                Text(card.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}

/// A square (or round) card in a shelf: songs play, everything else opens its page.
struct CardView: View {
    let card: Card
    @EnvironmentObject var player: PlayerService
    private let side: CGFloat = 150

    var body: some View {
        switch card.kind {
        case .song(let track):
            Button { player.play(track, in: [track]) } label: { label }.buttonStyle(.plain)
        case .route(let route):
            NavigationLink(value: route) { label }.buttonStyle(.plain)
        }
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 6) {
            Artwork(url: card.thumbnail)
                .frame(width: side, height: side)
                .clipShape(RoundedRectangle(cornerRadius: card.round ? side / 2 : 8))
            Text(card.title).font(.subheadline.weight(.medium)).lineLimit(2).multilineTextAlignment(.leading)
            Text(card.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
        }
        .frame(width: side, alignment: .topLeading)
    }
}

struct ShelfView: View {
    let shelf: Shelf
    @EnvironmentObject var player: PlayerService

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 0) {
                if let s = shelf.strapline { Text(s.uppercased()).font(.caption2).foregroundStyle(.secondary) }
                Text(shelf.title).font(.title2.bold())
            }
            .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                if shelf.songs.isEmpty {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(Array(shelf.cards.enumerated()), id: \.offset) { _, card in CardView(card: card) }
                    }
                    .padding(.horizontal, 16)
                } else {
                    LazyHStack(alignment: .top, spacing: 16) {
                        ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                            VStack(spacing: 8) {
                                ForEach(column) { track in
                                    Button { player.play(track, in: shelf.songs) } label: {
                                        TrackRow(track: track, highlighted: player.current?.id == track.id)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .frame(width: UIScreen.main.bounds.width - 64)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
        }
    }

    private var columns: [[Track]] {
        let n = max(shelf.rows, 1)
        return stride(from: 0, to: shelf.songs.count, by: n).map { Array(shelf.songs[$0..<min($0 + n, shelf.songs.count)]) }
    }
}

struct MiniPlayer: View {
    @EnvironmentObject var player: PlayerService

    var body: some View {
        if player.current != nil {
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
            .onTapGesture { player.showNowPlaying = true }
        }
    }
}

/// A centred message with a Retry button.
struct ErrorView: View {
    let message: String
    let retry: () -> Void
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "wifi.exclamationmark").font(.largeTitle).foregroundStyle(.secondary)
            Text(message).multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button("Retry", action: retry).buttonStyle(.bordered)
        }
        .padding(32)
        .frame(maxWidth: .infinity)
    }
}

func formatTime(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let s = Int(seconds)
    return String(format: "%d:%02d", s / 60, s % 60)
}
