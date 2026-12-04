import SwiftUI

/// What you can do with a song wherever it is listed: the long-press menu, the "⋯" button on
/// rows and Now Playing, and, in lists, the swipe actions. Everything the menu needs is
/// passed in (the player, the toasts, `SongActionCenter`) rather than read from the
/// environment, so the menu works however the system hosts it.
@MainActor
enum SongActions {
    static func playNext(_ track: Track, player: PlayerService, toasts: ToastCenter?) {
        // With nothing queued it simply plays: no toast needed, the mini player shows it.
        let starts = player.queue.isEmpty
        player.playNext(track)
        Haptics.success()
        if !starts { toasts?.show("Will play next", icon: "text.insert") }
    }

    static func addToQueue(_ track: Track, player: PlayerService, toasts: ToastCenter?) {
        let starts = player.queue.isEmpty
        player.addToQueue(track)
        Haptics.success()
        if !starts { toasts?.show("Added to queue", icon: "text.append") }
    }

    /// A buzz for how an action that went to YouTube Music ended.
    static func feel(_ outcome: SongActionOutcome) {
        switch outcome {
        case .done: Haptics.success()
        case .failed: Haptics.failure()
        case .needsSignIn, .skipped: break
        }
    }
}

/// Where a song is listed: anywhere (search, a shelf), on a page (its songs: "Go to" that
/// page is left out, and a playlist's own songs can be taken out of it), at position `index`
/// of the play queue (after the song playing), or as the song playing, on Now Playing.
enum SongMenuContext {
    case list
    case page(Route)
    case queue(index: Int)
    case nowPlaying
}

/// The items of a song's menu. No `@EnvironmentObject` here (see `SongActions`).
@MainActor
struct SongMenuItems: View {
    let track: Track
    let context: SongMenuContext
    @ObservedObject var center: SongActionCenter
    /// Shown in a `Menu` (the "⋯" buttons), not a long-press menu: only there does it offer
    /// Share…, as a share sheet started from a long-press menu is unreliable on iOS 16.
    var inMenu = false
    /// A song taken out of the playlist the list shows: the list drops its row.
    var onRemoved: ((Track) -> Void)?
    /// The song's download state, from the menu's host (which watches it, so the menu is
    /// rebuilt when it changes); nil reads it from the store as the menu is built.
    var downloadState: DownloadState? = nil

    var body: some View {
        queueItems
        playItems
        accountItems
        downloadItems
        Divider()
        goItems
        Divider()
        linkItems
    }

    // MARK: Groups

    @ViewBuilder private var queueItems: some View {
        if case .queue(let index) = context {
            Button { playNow(index) } label: { Label("Play now", systemImage: "play.fill") }
            Button(role: .destructive) { removeFromQueue(index) } label: {
                Label("Remove from queue", systemImage: "minus.circle")
            }
            Divider()
        }
    }

    @ViewBuilder private var playItems: some View {
        if showsPlayItems, let player = center.player {
            Button { SongActions.playNext(track, player: player, toasts: center.toasts) } label: {
                Label("Play next", systemImage: "text.insert")
            }
            Button { SongActions.addToQueue(track, player: player, toasts: center.toasts) } label: {
                Label("Add to queue", systemImage: "text.append")
            }
            Divider()
        }
    }

    @ViewBuilder private var accountItems: some View {
        Button { like() } label: { Label(likeTitle, systemImage: likeIcon) }
        Button { dislike() } label: { Label(dislikeTitle, systemImage: dislikeIcon) }
        Button { center.requestAddToPlaylist(track) } label: {
            Label("Add to playlist…", systemImage: "text.badge.plus")
        }
        if let playlistId = removablePlaylistId {
            Button(role: .destructive) { removeFromPlaylist(playlistId) } label: {
                Label("Remove from playlist", systemImage: "minus.circle")
            }
        }
    }

    @ViewBuilder private var downloadItems: some View {
        if DownloadsFeature.enabled {
            switch currentDownloadState {
            case .none:
                Button { download() } label: { Label("Download", systemImage: "arrow.down.circle") }
            case .queued, .downloading:
                Button { cancelDownload() } label: { Label("Cancel download", systemImage: "xmark.circle") }
            case .done:
                Button(role: .destructive) { removeDownload() } label: {
                    Label("Remove download", systemImage: "trash")
                }
            }
        }
    }

    @ViewBuilder private var goItems: some View {
        Button { startRadio() } label: {
            Label("Start radio", systemImage: "dot.radiowaves.left.and.right")
        }
        if let route = artistRoute {
            Button { center.open(route) } label: { Label("Go to artist", systemImage: "music.mic") }
        }
        if let route = albumRoute {
            Button { center.open(route) } label: { Label("Go to album", systemImage: "square.stack") }
        }
    }

    @ViewBuilder private var linkItems: some View {
        if let url = track.shareURL {
            if inMenu {
                ShareLink(item: url) { Label("Share…", systemImage: "square.and.arrow.up") }
            }
            Button {
                center.copyLink(track)
                Haptics.success()
            } label: {
                Label("Copy link", systemImage: "link")
            }
        }
    }

    // MARK: What shows

    private var currentDownloadState: DownloadState {
        downloadState ?? DownloadStore.shared.state(track.id)
    }

    private var showsPlayItems: Bool {
        switch context {
        case .list, .page: return true
        case .queue, .nowPlaying: return false
        }
    }

    /// "Remove like" only when the song is known to be liked; unknown says "Like" (liking a
    /// liked song again changes nothing).
    private var knownLiked: Bool { center.rating(of: track) == .like }
    private var likeTitle: String { knownLiked ? "Remove like" : "Like" }
    private var likeIcon: String { knownLiked ? "heart.slash" : "heart" }
    /// "Remove dislike" only when the song is known to be disliked, as for the like.
    private var knownDisliked: Bool { center.rating(of: track) == .dislike }
    private var dislikeTitle: String { knownDisliked ? "Remove dislike" : "Dislike" }
    private var dislikeIcon: String { knownDisliked ? "hand.thumbsdown.fill" : "hand.thumbsdown" }

    /// The page this list is, so "Go to" it again is left out.
    private var currentPage: Route? {
        if case .page(let route) = context { return route }
        return nil
    }

    private var artistRoute: Route? {
        guard let route = track.artistRoute, route != currentPage else { return nil }
        return route
    }

    private var albumRoute: Route? {
        guard let route = track.albumRoute, route != currentPage else { return nil }
        return route
    }

    /// The playlist this row can be taken out of: a playlist page (one of the account's own,
    /// as far as the id says: "PL…"; YouTube Music refuses the rest, said in a toast), a row
    /// with its entry id, signed in, and a list that can drop the row.
    private var removablePlaylistId: String? {
        guard onRemoved != nil, track.setVideoId != nil, center.signedIn else { return nil }
        guard case .page(let route) = context, case .playlist(let id) = route else { return nil }
        let bare: String = id.hasPrefix("VL") ? String(id.dropFirst(2)) : id
        return bare.hasPrefix("PL") ? id : nil
    }

    // MARK: Actions

    private func like() {
        let center = self.center
        let track = self.track
        Task { @MainActor in
            let outcome = await center.toggleLike(track)
            SongActions.feel(outcome)
        }
    }

    private func dislike() {
        let center = self.center
        let track = self.track
        Task { @MainActor in
            let outcome = await center.toggleDislike(track)
            SongActions.feel(outcome)
        }
    }

    private func startRadio() {
        let center = self.center
        let track = self.track
        Task { @MainActor in
            let outcome = await center.startRadio(track)
            SongActions.feel(outcome)
        }
    }

    private func removeFromPlaylist(_ playlistId: String) {
        let center = self.center
        let track = self.track
        let removed = onRemoved
        Task { @MainActor in
            let outcome = await center.remove(track, fromPlaylist: playlistId)
            SongActions.feel(outcome)
            if case .done = outcome { removed?(track) }
        }
    }

    /// Each checks the store again: the menu may have been built before the state changed.
    private func download() {
        let store = DownloadStore.shared
        guard store.state(track.id) == .none else { return }
        store.download([track])
        Haptics.success()
        center.toasts?.show("Downloading “\(track.title)”", icon: "arrow.down.circle")
    }

    private func cancelDownload() {
        let store = DownloadStore.shared
        switch store.state(track.id) {
        case .queued, .downloading: store.cancel(track.id)
        case .none, .done: return
        }
    }

    private func removeDownload() {
        let store = DownloadStore.shared
        guard store.state(track.id) == .done else { return }
        store.remove(track.id)
        center.toasts?.show("Download removed", icon: "trash")
    }

    /// Only if the song is still where the menu found it (the queue may have moved on).
    private func stillAt(_ index: Int, in player: PlayerService) -> Bool {
        player.queue.indices.contains(index) && player.queue[index].id == track.id && index > player.index
    }

    private func playNow(_ index: Int) {
        guard let player = center.player, stillAt(index, in: player) else { return }
        player.jump(to: index)
    }

    /// `removeUpcoming` counts from the song after the one playing.
    private func removeFromQueue(_ index: Int) {
        guard let player = center.player, stillAt(index, in: player) else { return }
        player.removeUpcoming(at: IndexSet(integer: index - player.index - 1))
    }
}

/// Swipe a song row in a List to the left: Add to queue (a full swipe) or Play next.
struct SongSwipeActions: View {
    let track: Track
    let player: PlayerService
    let toasts: ToastCenter?

    var body: some View {
        Button { SongActions.addToQueue(track, player: player, toasts: toasts) } label: {
            Label("Add to queue", systemImage: "text.append")
        }
        .tint(.indigo)
        Button { SongActions.playNext(track, player: player, toasts: toasts) } label: {
            Label("Play next", systemImage: "text.insert")
        }
        .tint(.orange)
    }
}

/// The long-press menu, with the action center from the environment handed in explicitly.
private struct SongMenuModifier: ViewModifier {
    let track: Track
    let context: SongMenuContext
    let onRemoved: ((Track) -> Void)?
    @Environment(\.songActions) private var center
    /// The song's download, so the menu says Download, Cancel or Remove as it now is.
    @StateObject private var download = DownloadStateWatcher(coarse: true)

    func body(content: Content) -> some View {
        content
            .contextMenu {
                if let center {
                    SongMenuItems(track: track, context: context, center: center, inMenu: false,
                                  onRemoved: onRemoved, downloadState: download.shown(for: track.id))
                }
            }
            .onAppear { download.watch(track.id) }
            .onChange(of: track.id) { download.watch($0) }
    }
}

/// The long-press menu and, for a row of a List, the swipe actions.
private struct SongRowActionsModifier: ViewModifier {
    let track: Track
    let context: SongMenuContext
    let onRemoved: ((Track) -> Void)?
    @Environment(\.songActions) private var center

    func body(content: Content) -> some View {
        content
            .modifier(SongMenuModifier(track: track, context: context, onRemoved: onRemoved))
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                if let player = center?.player {
                    SongSwipeActions(track: track, player: player, toasts: center?.toasts)
                }
            }
    }
}

/// The "⋯" at the end of a song row: the same menu as a long press, for those who don't
/// know to press and hold. Put it beside the row's play button, never inside its label.
struct SongMoreButton: View {
    let track: Track
    var context: SongMenuContext = .list
    var onRemoved: ((Track) -> Void)?
    @Environment(\.songActions) private var center
    /// The song's download, so the menu says Download, Cancel or Remove as it now is.
    @StateObject private var download = DownloadStateWatcher(coarse: true)

    var body: some View {
        if let center {
            Menu {
                SongMenuItems(track: track, context: context, center: center, inMenu: true,
                              onRemoved: onRemoved, downloadState: download.shown(for: track.id))
            } label: {
                moreGlyph
            }
            .accessibilityLabel("More actions for \(track.title)")
            .onAppear { download.watch(track.id) }
            .onChange(of: track.id) { download.watch($0) }
        }
    }

    private var moreGlyph: some View {
        Image(systemName: "ellipsis")
            .font(.body.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(width: 34, height: 44)
            .contentShape(Rectangle())
    }
}

/// Now Playing's "⋯": like, add to a playlist, radio, the artist and album, share.
struct NowPlayingMoreButton: View {
    let track: Track?
    @Environment(\.songActions) private var center

    var body: some View {
        if let track, let center {
            Menu {
                SongMenuItems(track: track, context: .nowPlaying, center: center, inMenu: true)
            } label: {
                moreGlyph
            }
            .accessibilityLabel("More actions")
        }
    }

    private var moreGlyph: some View {
        Image(systemName: "ellipsis.circle.fill")
            .font(.title2)
            .symbolRenderingMode(.hierarchical)
            .foregroundColor(.white.opacity(0.85))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }
}

/// Now Playing's heart: a tap likes the song playing, or takes the like away; press and
/// hold for Dislike (which skips the song, as YouTube Music does). Filled in the accent
/// colour when the song is known to be liked: from a like made here, from Liked songs as
/// last read, or from the rating read while Now Playing is open. Signed out it shows dim,
/// and a tap says how to sign in.
struct NowPlayingLikeButton: View {
    let track: Track?
    @Environment(\.songActions) private var center

    var body: some View {
        if let track, let center {
            NowPlayingLikeControl(track: track, center: center)
        }
    }
}

@MainActor
private struct NowPlayingLikeControl: View {
    let track: Track
    @ObservedObject var center: SongActionCenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var rating: SongRating? { center.rating(of: track) }
    private var liked: Bool { rating == .like }
    private var disliked: Bool { rating == .dislike }

    private var iconName: String {
        if liked { return "heart.fill" }
        if disliked { return "hand.thumbsdown.fill" }
        return "heart"
    }

    private var iconColor: Color {
        if liked { return Color.accentColor }
        return Color.white.opacity(center.signedIn ? 0.85 : 0.45)
    }

    var body: some View {
        Menu {
            Button { toggleLike() } label: {
                Label(liked ? "Remove like" : "Like", systemImage: liked ? "heart.slash" : "heart")
            }
            Button { toggleDislike() } label: {
                Label(disliked ? "Remove dislike" : "Dislike", systemImage: disliked ? "hand.thumbsdown.fill" : "hand.thumbsdown")
            }
        } label: {
            glyph
        } primaryAction: {
            toggleLike()
        }
        .accessibilityLabel(liked ? "Remove like" : "Like")
        .accessibilityValue(liked ? "Liked" : (disliked ? "Disliked" : ""))
        .accessibilityHint("Press and hold to dislike")
        .accessibilityAction(named: Text(disliked ? "Remove dislike" : "Dislike")) { toggleDislike() }
    }

    /// A glassy round button, like the "⋯" beside it.
    private var glyph: some View {
        ZStack {
            Circle().fill(Color.white.opacity(liked ? 0.18 : 0.12))
            Image(systemName: iconName)
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(iconColor)
                .id(iconName)
                .transition(glyphTransition)
        }
        .frame(width: 34, height: 34)
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: iconName)
    }

    private var glyphTransition: AnyTransition {
        reduceMotion ? AnyTransition.opacity : AnyTransition.scale(scale: 0.5).combined(with: .opacity)
    }

    /// A tap at once (the heart changes at once too); a failure buzz if it's refused.
    private func toggleLike() {
        let center = self.center
        let track = self.track
        if center.signedIn { Haptics.impact(liked ? .light : .medium) }
        Task { @MainActor in
            let outcome = await center.toggleLike(track)
            if case .failed = outcome { Haptics.failure() }
        }
    }

    private func toggleDislike() {
        let center = self.center
        let track = self.track
        if center.signedIn { Haptics.impact(.medium) }
        Task { @MainActor in
            let outcome = await center.toggleDislike(track)
            if case .failed = outcome { Haptics.failure() }
        }
    }
}

/// What Now Playing needs for song actions started on it: the playlist picker (shown over
/// it, as nothing can be shown from under it) and the toasts (the app's own are under it).
private struct NowPlayingSongActionsModifier: ViewModifier {
    @Environment(\.songActions) private var center

    @ViewBuilder func body(content: Content) -> some View {
        if let center {
            content.modifier(NowPlayingActionsHost(center: center))
        } else {
            content
        }
    }
}

private struct NowPlayingActionsHost: ViewModifier {
    @ObservedObject var center: SongActionCenter

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) { toastLayer }
            .sheet(item: $center.nowPlayingPicker) { request in
                AddToPlaylistView(track: request.track, center: center)
            }
    }

    @ViewBuilder private var toastLayer: some View {
        if let toasts = center.toasts {
            SheetToastOverlay(center: toasts)
        }
    }
}

/// The playlist picker for menus outside Now Playing, on the app's root.
private struct RootPlaylistPickerHost: ViewModifier {
    @ObservedObject var center: SongActionCenter

    func body(content: Content) -> some View {
        content.sheet(item: $center.rootPicker) { request in
            AddToPlaylistView(track: request.track, center: center)
        }
    }
}

extension View {
    /// The song's long-press menu.
    func songMenu(_ track: Track, in context: SongMenuContext = .list, onRemoved: ((Track) -> Void)? = nil) -> some View {
        modifier(SongMenuModifier(track: track, context: context, onRemoved: onRemoved))
    }

    /// The song's long-press menu (the player and toasts now come with the action center).
    func songMenu(_ track: Track, in context: SongMenuContext = .list, player: PlayerService, toasts: ToastCenter?) -> some View {
        modifier(SongMenuModifier(track: track, context: context, onRemoved: nil))
    }

    /// The long-press menu and, for a row of a List, the swipe actions.
    func songRowActions(_ track: Track, in context: SongMenuContext = .list, onRemoved: ((Track) -> Void)? = nil) -> some View {
        modifier(SongRowActionsModifier(track: track, context: context, onRemoved: onRemoved))
    }

    /// The playlist picker and toasts for song actions started on Now Playing.
    func nowPlayingSongActions() -> some View {
        modifier(NowPlayingSongActionsModifier())
    }

    /// The playlist picker for song menus everywhere but Now Playing.
    func rootPlaylistPicker(_ center: SongActionCenter) -> some View {
        modifier(RootPlaylistPickerHost(center: center))
    }
}
