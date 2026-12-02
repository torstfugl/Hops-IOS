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
    @EnvironmentObject var nav: NavModel
    @Environment(\.songActions) private var actions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The bars slide away while searching; with Reduce Motion they only fade.
    private var barsTransition: AnyTransition {
        reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity)
    }

    var body: some View {
        ZStack {
            layer(.home) { TabStack(nav: nav, tab: .home) { HomeView() } }
            layer(.search) { TabStack(nav: nav, tab: .search) { SearchView() } }
            layer(.library) { TabStack(nav: nav, tab: .library) { LibraryView() } }
            layer(.settings) { SettingsView() }
        }
        .animation(.easeInOut(duration: 0.3), value: ui.tab)
        .task(id: player.current?.thumbnail) { await theme.follow(player.current?.thumbnail) }
        // The playing song's like, for Now Playing's menu: read only while it is open.
        .task(id: ratingKey) { await loadRating() }
        .overlay(alignment: .bottom) {
            if !ui.searching {
                // Two floating pills: the mini player stacked on the tab bar.
                VStack(spacing: 0) {
                    MiniPlayer()
                    TabBar(selection: $ui.tab) { nav.reselect($0) }
                }
                // The pill rises into place when the first song starts.
                .animation(.spring(response: 0.4, dampingFraction: 0.85), value: player.current == nil)
                // Without a home indicator there's no margin under the bars: keep them off the edge.
                .padding(.bottom, barsDrop > 0 ? 0 : 8)
                .background(
                    GeometryReader { g in
                        Color.clear.preference(key: BottomBarHeightKey.self, value: g.size.height)
                    }
                )
                // Into the home indicator's margin, as far as clears the indicator. (After the
                // measurement: the screens' content keeps clear of the bars either way.)
                .offset(y: barsDrop)
                .transition(barsTransition)
            }
        }
        .onPreferenceChange(BottomBarHeightKey.self) { height in
            DispatchQueue.main.async { ui.bottomInset = height }
        }
        // Above the bars, by the height they report.
        .overlay(alignment: .bottom) { ToastOverlay() }
        .animation(.easeInOut(duration: 0.28), value: ui.searching)
        .sheet(isPresented: $player.showNowPlaying) {
            NowPlayingView()
                .environmentObject(player)
                .environment(\.songActions, actions)
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $auth.showSignIn) {
            SignInView().environmentObject(auth)
        }
        .modifier(RootPickerIfReady(center: actions))
    }

    /// How far the floating bars sink below the safe area, into the home indicator's margin
    /// (34 pt on iPhones that have one, 0 on those with a Home button): far enough that the
    /// tab pill doesn't hover high above the edge, not so far it meets the indicator.
    private var barsDrop: CGFloat {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows: [UIWindow] = scenes.flatMap { $0.windows }
        let window: UIWindow? = windows.first(where: { $0.isKeyWindow }) ?? windows.first
        let inset: CGFloat = window?.safeAreaInsets.bottom ?? 0
        return min(12, (inset * 0.4).rounded())
    }

    /// The song Now Playing shows while it is open, nil otherwise.
    private var ratingKey: String? {
        player.showNowPlaying ? player.current?.id : nil
    }

    private func loadRating() async {
        guard let id = ratingKey, let actions else { return }
        // A moment's wait: skipping through songs doesn't send a request for each.
        try? await Task.sleep(nanoseconds: 600_000_000)
        if Task.isCancelled { return }
        await actions.loadRating(id)
    }

    private func layer<Content: View>(_ t: AppTab, @ViewBuilder _ content: () -> Content) -> some View {
        content()
            .environment(\.screenTab, t)
            .opacity(ui.tab == t ? 1 : 0)
            .allowsHitTesting(ui.tab == t)
            .accessibilityHidden(ui.tab != t)
    }
}

/// The playlist picker on the root, once the action center is in the environment.
private struct RootPickerIfReady: ViewModifier {
    let center: SongActionCenter?

    @ViewBuilder func body(content: Content) -> some View {
        if let center {
            content.rootPlaylistPicker(center)
        } else {
            content
        }
    }
}

/// The tabs as a floating glass pill, like the mini player's above it: the selected tab sits
/// in a capsule that slides to the one tapped.
struct TabBar: View {
    @Binding var selection: AppTab
    /// The tab already selected was tapped again (back to its first page, or to its top).
    var reselect: (AppTab) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var highlight

    private func traits(_ t: AppTab) -> AccessibilityTraits {
        selection == t ? [.isButton, .isSelected] : .isButton
    }

    private func tap(_ t: AppTab) {
        if selection == t {
            reselect(t)
        } else {
            Haptics.selection()
            selection = t
        }
    }

    /// The capsule slides; with Reduce Motion it just moves.
    private var slide: Animation? {
        reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.82)
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(AppTab.allCases, id: \.self) { t in
                Button { tap(t) } label: { item(t) }
                    .buttonStyle(PressableStyle(scale: 0.92))
                    .accessibilityLabel(t.title)
                    .accessibilityAddTraits(traits(t))
            }
        }
        .animation(slide, value: selection)
        // The largest text sizes would push the bar over the content: it stops growing here.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(5)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.primary.opacity(0.1)))
        .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
        .padding(.horizontal, 12)
    }

    private func item(_ t: AppTab) -> some View {
        let selected: Bool = selection == t
        return VStack(spacing: 2) {
            Image(systemName: t.icon).font(.system(size: 18, weight: .medium))
            Text(t.title).font(.caption2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.7)
        }
        .foregroundColor(selected ? .accentColor : .secondary)
        // As tall as the mini player's pill above, with the pill's padding; well over 44 pt.
        .frame(maxWidth: .infinity, minHeight: 50)
        .background {
            if selected {
                Capsule()
                    .fill(Color.primary.opacity(0.14))
                    .matchedGeometryEffect(id: "selectedTab", in: highlight)
            }
        }
        .contentShape(Rectangle())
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
        case .downloads: DownloadsView()
        }
    }
}

// MARK: Shared pieces

/// A cover: decoded off the main thread, downsized to what it's drawn at, and remembered.
struct Artwork: View {
    let url: URL?
    let pixels: CGFloat
    @State private var image: UIImage?

    init(url: URL?, pixels: CGFloat = 420) {
        self.url = url
        self.pixels = pixels
        // Already decoded: shown on the first frame, instead of the placeholder for a frame
        // or two until the task below runs (a blink on Now Playing's morph and on rows
        // scrolled back into view).
        _image = State(initialValue: url.flatMap { ImageCache.cached($0, pixels: pixels) })
    }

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
    /// This song's download, watched on its own: a download's progress redraws only its rows.
    @StateObject private var download = DownloadStateWatcher()

    var body: some View {
        row
            .onAppear { download.watch(track.id) }
            .onChange(of: track.id) { download.watch($0) }
    }

    /// The download mark to show, nil for none.
    private var downloadMark: DownloadState? {
        let state: DownloadState = download.shown(for: track.id)
        return state == .none ? nil : state
    }

    private var row: some View {
        HStack(spacing: 12) {
            if let number {
                ZStack {
                    if highlighted { PlayingBars(animating: player.isPlaying, color: .primary) }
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
            if let mark = downloadMark { DownloadBadge(state: mark) }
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
            Button { player.play(track, in: [track]) } label: { label }
                .buttonStyle(PressableStyle())
                .songMenu(track)
        case .route(let route):
            NavigationLink(value: route) { label }.buttonStyle(PressableStyle())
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
                                ForEach(column) { track in songRow(track) }
                            }
                            .frame(width: UIScreen.main.bounds.width - 64)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
        }
    }

    /// A song plays when tapped; its "⋯" opens the song menu, as a long press does.
    private func songRow(_ track: Track) -> some View {
        let highlighted: Bool = player.current?.id == track.id
        return HStack(spacing: 2) {
            Button { player.play(track, in: shelf.songs) } label: {
                TrackRow(track: track, highlighted: highlighted)
            }
            .buttonStyle(PressableStyle(scale: 0.98))
            SongMoreButton(track: track)
        }
        .songMenu(track)
    }

    private var columns: [[Track]] {
        let n = max(shelf.rows, 1)
        return stride(from: 0, to: shelf.songs.count, by: n).map { Array(shelf.songs[$0..<min($0 + n, shelf.songs.count)]) }
    }
}

/// A floating pill: the cover (with the song's progress as a ring around it), the title,
/// play/pause and next. Tap it or swipe it up for Now Playing; swipe it left for the next
/// song, right for the previous one (or back to the start, as the button does).
struct MiniPlayer: View {
    @EnvironmentObject var player: PlayerService
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The finger's live drag. SwiftUI resets it (springing back) when the drag ends or is
    /// cancelled (a call banner, Control Center), so the pill can't be left pushed aside.
    @GestureState(resetTransaction: Transaction(animation: .spring(response: 0.35, dampingFraction: 0.8)))
    private var drag = PillDrag()
    /// The slide out and back in of a committed skip.
    @State private var slideX: CGFloat = 0
    /// A skip's slide is running: new drags are ignored until it is done.
    @State private var skipping = false
    /// The axis the current drag locked to, kept where `onEnded` can read it (the gesture
    /// state may already be reset there). Keyed by the drag's start point, so a lock left by a
    /// cancelled drag (which never reaches `onEnded`) is recognised and ignored.
    @State private var lock: PillLock?

    var body: some View {
        if let track = player.current {
            pill(track).transition(pillTransition)
        }
    }

    private func pill(_ track: Track) -> some View {
        HStack(spacing: 10) {
            cover(track)
            titles(track)
            Spacer(minLength: 4)
            Button { player.togglePlay() } label: { playGlyph }
                .accessibilityLabel(player.wantsPlayback ? "Pause" : "Play")
            Button { player.next() } label: {
                Image(systemName: "forward.fill").font(.title3).frame(width: 34, height: 34)
            }
            .accessibilityLabel("Next")
        }
        .buttonStyle(PressableStyle(scale: 0.85))
        .padding(.leading, 8).padding(.trailing, 14).padding(.vertical, 7)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.primary.opacity(0.1)))
        .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
        // The shape moves with the offset: only the pill itself (not the margins around it,
        // nor its old place while it is slid away) takes taps and swipes.
        .contentShape(Capsule())
        .offset(x: shownX, y: drag.y)
        .opacity(dragOpacity)
        .onTapGesture { if !skipping { open() } }
        // A plain `.gesture`, not a simultaneous one (a release over Next would skip twice).
        // Needs a check on the device: if a drag that starts on play/pause or Next doesn't
        // move the pill, `.highPriorityGesture` is the fallback (taps on them must still work).
        .gesture(swipe)
        .accessibilityAction(named: "Open Now Playing") { open() }
        // Titles keep one line; past this size the pill would crowd out its buttons.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.horizontal, 12).padding(.bottom, 8)
    }

    private var shownX: CGFloat { drag.x + slideX }

    private var pillTransition: AnyTransition {
        reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity)
    }

    private func cover(_ track: Track) -> some View {
        ZStack {
            Artwork(url: track.thumbnail, pixels: 140).frame(width: 40, height: 40).clipShape(Circle())
            // Loading: a small spinner over the cover, so nothing else in the pill moves.
            if player.isLoading {
                ZStack {
                    Circle().fill(Color.black.opacity(0.45))
                    ProgressView().tint(.white).scaleEffect(0.7)
                }
                .frame(width: 40, height: 40)
                .transition(.opacity)
            }
            ProgressRing(clock: player.clock, duration: player.duration).frame(width: 46, height: 46)
        }
        .accessibilityHidden(true)
        .animation(.easeInOut(duration: 0.2), value: player.isLoading)
    }

    /// The title and artist cross-fade when the song changes. A ZStack, so the old and the new
    /// overlap in place while they fade (an HStack would make the pill's layout jump).
    private func titles(_ track: Track) -> some View {
        ZStack(alignment: .leading) {
            VStack(alignment: .leading, spacing: 1) {
                Text(track.title).lineLimit(1).font(.subheadline.weight(.semibold))
                Text(track.artist).lineLimit(1).font(.caption).foregroundStyle(.secondary)
            }
            .id(track.id)
            .transition(.opacity)
        }
        .animation(.easeInOut(duration: 0.3), value: player.current?.id)
    }

    private var playGlyph: some View {
        ZStack {
            Image(systemName: player.wantsPlayback ? "pause.fill" : "play.fill")
                .id(player.wantsPlayback)
                .transition(glyphTransition)
        }
        .font(.title3)
        .frame(width: 34, height: 34)
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: player.wantsPlayback)
    }

    private var glyphTransition: AnyTransition {
        reduceMotion ? .opacity : .scale(scale: 0.5).combined(with: .opacity)
    }

    /// The pill fades a little as it is dragged sideways, and on its way out on a skip.
    private var dragOpacity: Double {
        let width = max(UIScreen.main.bounds.width, 1)
        return 1 - 0.6 * Double(min(abs(shownX) / width, 1))
    }

    private func open() {
        player.showNowPlaying = true
    }

    // MARK: Swipes

    /// Up opens Now Playing; sideways skips. It needs a few points of movement first, so a tap
    /// on play/pause or next stays a tap. The axis is chosen at the first change and kept, so
    /// a diagonal drag doesn't jitter between the two.
    private var swipe: some Gesture {
        DragGesture(minimumDistance: 14)
            .updating($drag) { value, state, _ in
                if skipping { return }
                let dx = value.translation.width, dy = value.translation.height
                if state.axis == nil { state.axis = abs(dx) > abs(dy) ? Axis.horizontal : Axis.vertical }
                if state.axis == Axis.horizontal {
                    state.x = dx
                    state.y = 0
                } else {
                    state.x = 0
                    // Up follows the finger with some resistance; down barely moves.
                    state.y = dy < 0 ? dy * 0.35 : dy * 0.1
                }
            }
            .onChanged { value in
                guard !skipping, lock?.start != value.startLocation else { return }
                let t = value.translation
                // The same first value `.updating` locks its axis on, so the two agree.
                lock = PillLock(start: value.startLocation, axis: abs(t.width) > abs(t.height) ? Axis.horizontal : Axis.vertical)
            }
            .onEnded { value in
                let axis: Axis? = lock?.start == value.startLocation ? lock?.axis : nil
                lock = nil
                if skipping { return }
                let dx = value.translation.width, dy = value.translation.height
                let px = value.predictedEndTranslation.width, py = value.predictedEndTranslation.height
                // Both the drag and the release must point the same way: a flick back cancels.
                let draggedUp: Bool = dy < -40 && abs(dy) > 1.5 * abs(dx) && py < 0
                let flungUpFast: Bool = py < -120 && abs(py) > 1.5 * abs(px) && dy < 0
                // Only in the direction the drag locked to: a vertical drag that wanders sideways
                // doesn't skip, a sideways one that ends steeply upward doesn't open.
                let flungUp: Bool = axis == Axis.vertical && (draggedUp || flungUpFast)
                let sameWay: Bool = (dx < 0) == (px < 0)
                let farEnough: Bool = abs(dx) > 70 || abs(px) > 160
                let sideways: Bool = axis == Axis.horizontal && sameWay && farEnough
                if flungUp {
                    Haptics.impact(.light)
                    open()
                } else if sideways {
                    skip(forward: px < 0)
                }
                // Otherwise the drag springs back by itself (the gesture state's reset).
            }
    }

    /// Commits a sideways swipe: the song changes at once; the pill slides out the way it was
    /// thrown and comes back in from the other side. Previous restarts the song when it is a
    /// few seconds in (as the button does): then the pill just springs back, as it does with
    /// Reduce Motion.
    private func skip(forward: Bool) {
        Haptics.impact(.medium)
        let restarts = !forward && (player.position > 3 || player.index == 0)
        if forward { player.next() } else { player.previous() }
        if reduceMotion || restarts { return }
        skipping = true
        let width = UIScreen.main.bounds.width
        withAnimation(.easeIn(duration: 0.15)) { slideX = forward ? -width : width }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 160_000_000)
            // Jump, unanimated, fully off screen on the other side; a frame later (so the jump
            // is drawn first) spring back in.
            slideX = forward ? width : -width
            try? await Task.sleep(nanoseconds: 20_000_000)
            withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { slideX = 0 }
            try? await Task.sleep(nanoseconds: 450_000_000)
            skipping = false
        }
    }
}

/// Where the mini player's drag started and the axis it locked to.
private struct PillLock {
    var start: CGPoint
    var axis: Axis
}

/// The mini player's live drag: the axis it was locked to at the first change, and the offset.
private struct PillDrag: Equatable {
    var axis: Axis?
    var x: CGFloat = 0
    var y: CGFloat = 0
}

/// How far into the song it is, as a ring in the accent colour.
private struct ProgressRing: View {
    @ObservedObject var clock: PlaybackClock
    let duration: Double

    var body: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.15), lineWidth: 2.5)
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
            Image(systemName: message == offlineMessage ? "wifi.slash" : "exclamationmark.triangle")
                .font(.largeTitle).foregroundStyle(.secondary)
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    /// With Reduce Motion it only fades, without the slide.
    private var rise: CGFloat { shown || reduceMotion ? 0 : 10 }

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: rise)
            .onAppear { withAnimation(.easeOut(duration: 0.45).delay(delay)) { shown = true } }
    }
}

extension View {
    func fadeIn(delay: Double = 0) -> some View { modifier(FadeIn(delay: delay)) }
}
