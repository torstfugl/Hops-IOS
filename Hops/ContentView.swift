import SwiftUI

/// Screen-wide UI state: while the search field is in use, the tab bar and the player get
/// out of the way (as in Apple Music).
final class UIState: ObservableObject {
    @Published var searching = false
    @Published var tab: AppTab = .home
    /// How much room the mini player and tab bar take at the bottom (0 while they are hidden).
    /// Every screen reserves it, so its last row can scroll clear of them.
    @Published var bottomInset: CGFloat = 0
}

/// The height of the bottom bars, reported up to the root.
struct BottomBarHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Leaves room under a screen's content for the bars. (A safe-area inset on the root doesn't
/// reach inside a NavigationStack, which is why lists used to scroll underneath them.)
struct BottomBarInset: ViewModifier {
    @EnvironmentObject private var ui: UIState

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear.frame(height: ui.bottomInset)
        }
    }
}

extension View {
    func bottomBarInset() -> some View { modifier(BottomBarInset()) }
}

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
    @EnvironmentObject var theme: Theme
    @EnvironmentObject var ui: UIState
    @State private var tab: AppTab = .home

    var body: some View {
        ZStack {
            layer(.home) { HomeView() }
            layer(.search) { SearchView() }
            layer(.library) { LibraryView() }
            layer(.settings) { SettingsView() }
        }
        .animation(.easeInOut(duration: 0.3), value: tab)
        .onChange(of: tab) { ui.tab = $0 }
        .task(id: player.current?.thumbnail) { await theme.follow(player.current?.thumbnail) }
        .overlay(alignment: .bottom) {
            if !ui.searching {
                VStack(spacing: 0) {
                    MiniPlayer()
                    TabBar(selection: $tab)
                }
                .background(
                    GeometryReader { g in
                        Color.clear.preference(key: BottomBarHeightKey.self, value: g.size.height)
                    }
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onPreferenceChange(BottomBarHeightKey.self) { height in
            DispatchQueue.main.async { ui.bottomInset = height }
        }
        .animation(.easeInOut(duration: 0.28), value: ui.searching)
        .sheet(isPresented: $player.showNowPlaying) {
            NowPlayingView()
                .environmentObject(player)
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $auth.showSignIn) {
            SignInView().environmentObject(auth)
        }
    }

    private func layer<Content: View>(_ t: AppTab, @ViewBuilder _ content: () -> Content) -> some View {
        content()
            .environment(\.screenTab, t)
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

/// A cover: decoded off the main thread, downsized to what it's drawn at, and remembered.
struct Artwork: View {
    let url: URL?
    var pixels: CGFloat = 420
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary).overlay(Image(systemName: "music.note").foregroundStyle(.secondary))
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: .fill).transition(.opacity)
            }
        }
        .task(id: url) {
            guard let url else { image = nil; return }
            if let hit = ImageCache.cached(url, pixels: pixels) { image = hit; return }
            let loaded = await ImageCache.load(url, pixels: pixels)
            withAnimation(.easeIn(duration: 0.25)) { image = loaded }
        }
    }
}

struct TrackRow: View {
    let track: Track
    var highlighted = false
    var number: Int?
    @EnvironmentObject var player: PlayerService

    var body: some View {
        HStack(spacing: 12) {
            if let number {
                ZStack {
                    if highlighted { PlayingBars(animating: player.isPlaying) }
                    else { Text("\(number)").font(.subheadline).monospacedDigit().foregroundStyle(.secondary) }
                }
                .frame(width: 24)
            } else {
                // 48 pt at 3x: decoding 420 px for it costs eight times the memory.
                Artwork(url: track.thumbnail, pixels: 150)
                    .frame(width: 48, height: 48)
                    .overlay {
                        if highlighted {
                            ZStack { Color.black.opacity(0.5); PlayingBars(animating: player.isPlaying) }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6))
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
            Artwork(url: card.thumbnail, pixels: 180)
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
            Artwork(url: card.thumbnail, pixels: 450)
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

/// A floating pill: the cover (with the song's progress as a ring around it), the title,
/// play/pause and next.
struct MiniPlayer: View {
    @EnvironmentObject var player: PlayerService

    var body: some View {
        if player.current != nil {
            HStack(spacing: 10) {
                ZStack {
                    Artwork(url: player.current?.thumbnail, pixels: 140).frame(width: 40, height: 40).clipShape(Circle())
                    ProgressRing(clock: player.clock, duration: player.duration).frame(width: 46, height: 46)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(player.current?.title ?? "").lineLimit(1).font(.subheadline.weight(.semibold))
                    Text(player.current?.artist ?? "").lineLimit(1).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if player.isLoading { ProgressView() }
                Button { player.togglePlay() } label: {
                    Image(systemName: player.wantsPlayback ? "pause.fill" : "play.fill").font(.title3).frame(width: 34, height: 34)
                }
                Button { player.next() } label: {
                    Image(systemName: "forward.fill").font(.title3).frame(width: 34, height: 34)
                }
            }
            .buttonStyle(.plain)
            .padding(.leading, 8).padding(.trailing, 14).padding(.vertical, 7)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.1)))
            .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
            .padding(.horizontal, 12).padding(.bottom, 8)
            .contentShape(Capsule())
            .onTapGesture { player.showNowPlaying = true }
        }
    }
}

/// How far into the song it is, as a ring in the accent colour.
private struct ProgressRing: View {
    @ObservedObject var clock: PlaybackClock
    let duration: Double

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.15), lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: min(1, max(0, clock.position / max(duration, 1))))
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
    }
}

/// A centred message with a Retry button.
struct ErrorView: View {
    let message: String
    let retry: () -> Void
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.secondary)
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


/// Fades (and eases up) a view in as it first appears: content that loads in, or scrolls
/// into view, arrives softly instead of popping.
struct FadeIn: ViewModifier {
    var delay: Double = 0
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 10)
            .onAppear { withAnimation(.easeOut(duration: 0.45).delay(delay)) { shown = true } }
    }
}

extension View {
    func fadeIn(delay: Double = 0) -> some View { modifier(FadeIn(delay: delay)) }
}
