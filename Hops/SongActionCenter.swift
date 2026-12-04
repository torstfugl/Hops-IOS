import SwiftUI
import UIKit

/// What became of a song action, so the view that started it can buzz accordingly (haptics
/// stay at the view's call site).
enum SongActionOutcome {
    case done
    case failed
    /// Not signed in: a toast said so, nothing was tried.
    case needsSignIn
    /// Nothing to do (the song changed meanwhile, say).
    case skipped
}

/// The song actions that need more than the player: liking, playlists, radio, opening the
/// artist or album, copying a link. One object for the whole app, handed to song menus
/// explicitly (a menu's content must not read environment objects). It knows the player,
/// the account, the toasts and the navigation from `attach`, done once at launch.
@MainActor
final class SongActionCenter: ObservableObject {
    /// "Add to playlist…" was chosen for `track`: the picker shows over the screens, or over
    /// Now Playing when that is open (a sheet can't be shown from under another).
    struct PickerRequest: Identifiable {
        let id = UUID()
        let track: Track
    }

    /// Ratings this app knows: from likes made here, and the playing song's while Now
    /// Playing is open. A song not in here shows a plain "Like".
    @Published private(set) var ratings: [String: SongRating] = [:]
    @Published var rootPicker: PickerRequest?
    @Published var nowPlayingPicker: PickerRequest?

    private(set) weak var player: PlayerService?
    private(set) weak var auth: AuthService?
    private(set) weak var ui: UIState?
    private(set) weak var toasts: ToastCenter?
    private(set) weak var nav: NavModel?

    /// The sign-in `ratings` belong to: another account's (or none) aren't shown.
    private var ratingsEpoch = -1
    /// Songs whose rating is being changed, and by how many changes: a rating read
    /// meanwhile is older than the change.
    private var changing: [String: Int] = [:]
    /// Each song's latest rating write. The next one waits for it, so rapid taps reach
    /// YouTube Music in the order they were made (a like then its removal, not the reverse).
    private var ratingWrites: [String: Task<Void, Error>] = [:]
    /// Each song's latest rating change (a count across songs): a failed change is taken
    /// back only while it is still the latest, even if a later one set the same rating.
    private var latestChange: [String: Int] = [:]
    private var changeClock = 0
    /// The account's playlists, for the picker to show at once; kept per sign-in.
    private var playlistCache: (epoch: Int, cards: [Card])?

    func attach(player: PlayerService, auth: AuthService, ui: UIState, toasts: ToastCenter, nav: NavModel) {
        self.player = player
        self.auth = auth
        self.ui = ui
        self.toasts = toasts
        self.nav = nav
    }

    var signedIn: Bool { auth?.signedIn ?? false }

    /// False, with a toast saying how to sign in, when signed out.
    private func requireSignIn(_ what: String) -> Bool {
        if signedIn { return true }
        toasts?.show("Sign in to \(what): Library › Sign in", icon: "person.crop.circle.badge.exclamationmark")
        return false
    }

    private func failure(_ prefix: String, _ error: Error) {
        let why: String = friendlyMessage(error)
        toasts?.show("\(prefix). \(why)", icon: "exclamationmark.triangle.fill")
    }

    // MARK: Like

    private var accountEpoch: Int { auth?.epoch ?? -1 }

    func rating(of track: Track) -> SongRating? {
        guard ratingsEpoch == accountEpoch else { return nil }
        return ratings[track.id]
    }

    /// Forgets the ratings of an account signed out of since.
    private func syncRatingsAccount() {
        guard ratingsEpoch != accountEpoch else { return }
        ratings = [:]
        ratingsEpoch = accountEpoch
    }

    /// Like the song, or take its like away when it is known to be liked. The menu shows
    /// the change at once and goes back if YouTube Music refuses it.
    func toggleLike(_ track: Track) async -> SongActionOutcome {
        guard requireSignIn("like songs") else { return .needsSignIn }
        syncRatingsAccount()
        let id = track.id
        let before: SongRating? = ratings[id]
        let wasLiked = before == .like
        let target: SongRating = wasLiked ? .indifferent : .like
        ratings[id] = target
        changing[id, default: 0] += 1
        defer { endChange(id) }
        changeClock += 1
        let change: Int = changeClock
        latestChange[id] = change
        do {
            try await rateInTurn(id, to: target, from: before)
            if wasLiked {
                toasts?.show("Removed from Liked songs", icon: "heart.slash")
            } else {
                toasts?.show("Added to Liked songs", icon: "heart.fill")
            }
            return .done
        } catch {
            // Roll back, unless another change has replaced this one meanwhile.
            if latestChange[id] == change { ratings[id] = before }
            failure(wasLiked ? "Couldn't remove the like" : "Couldn't like “\(track.title)”", error)
            return .failed
        }
    }

    private func endChange(_ id: String) {
        let left: Int = (changing[id] ?? 1) - 1
        changing[id] = left > 0 ? left : nil
        if left <= 0 { latestChange[id] = nil }
    }

    /// Sends the rating after the song's earlier writes have finished (failed or not).
    private func rateInTurn(_ id: String, to target: SongRating, from before: SongRating?) async throws {
        let previous: Task<Void, Error>? = ratingWrites[id]
        let write = Task { @MainActor in
            _ = await previous?.result
            try await YTMClient.shared.setRating(id, to: target, from: before)
        }
        ratingWrites[id] = write
        defer { if ratingWrites[id] == write { ratingWrites[id] = nil } }
        try await write.value
    }

    /// Dislike the song (YouTube Music then plays less like it), or clear a dislike when it
    /// is known to be disliked. Disliking the song that is playing skips it at once, as
    /// YouTube Music does. Shown at once, and taken back if YouTube Music refuses it (the
    /// skip stays).
    func toggleDislike(_ track: Track) async -> SongActionOutcome {
        guard requireSignIn("dislike songs") else { return .needsSignIn }
        syncRatingsAccount()
        let id = track.id
        let before: SongRating? = ratings[id]
        let wasDisliked = before == .dislike
        let target: SongRating = wasDisliked ? .indifferent : .dislike
        ratings[id] = target
        changing[id, default: 0] += 1
        defer { endChange(id) }
        changeClock += 1
        let change: Int = changeClock
        latestChange[id] = change
        if !wasDisliked, let player, player.current?.id == id {
            player.next()
        }
        do {
            try await rateInTurn(id, to: target, from: before)
            if wasDisliked {
                toasts?.show("Dislike removed", icon: "hand.thumbsdown")
            } else {
                toasts?.show("Disliked “\(track.title)”", icon: "hand.thumbsdown.fill")
            }
            return .done
        } catch {
            if latestChange[id] == change { ratings[id] = before }
            failure(wasDisliked ? "Couldn't remove the dislike" : "Couldn't dislike “\(track.title)”", error)
            return .failed
        }
    }

    /// Songs a list of the account's liked songs (Liked Music) holds: liked, unless a
    /// change to one is under way here.
    func noteLiked(_ videoIds: [String]) {
        guard signedIn, !videoIds.isEmpty else { return }
        syncRatingsAccount()
        var updated: [String: SongRating] = ratings
        var changed = false
        for id in videoIds where changing[id] == nil && updated[id] != .like {
            updated[id] = .like
            changed = true
        }
        if changed { ratings = updated }
    }

    /// Reads the account's rating of `videoId` (one request), for the playing song while
    /// Now Playing is open. Quiet on failure: the menu then just says "Like".
    func loadRating(_ videoId: String) async {
        guard signedIn else { return }
        syncRatingsAccount()
        guard ratings[videoId] == nil else { return }
        let epoch: Int = accountEpoch
        do {
            let found = try await YTMClient.shared.songRating(videoId)
            guard let found, changing[videoId] == nil, epoch == accountEpoch, ratings[videoId] == nil else { return }
            ratings[videoId] = found
        } catch {
            return
        }
    }

    // MARK: Playlists

    /// Shows the playlist picker for `track` (signed in only).
    func requestAddToPlaylist(_ track: Track) {
        guard requireSignIn("add to playlists") else { return }
        let request = PickerRequest(track: track)
        // A moment's wait, so the menu it was chosen in has closed: a sheet asked for while a
        // menu is still on its way out can fail to show.
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let self else { return }
            if self.player?.showNowPlaying ?? false {
                self.nowPlayingPicker = request
            } else {
                self.rootPicker = request
            }
        }
    }

    /// The playlists kept from the last load, if they belong to this sign-in.
    var cachedPlaylists: [Card]? {
        guard let cache = playlistCache, cache.epoch == (auth?.epoch ?? -1) else { return nil }
        return cache.cards
    }

    func loadPlaylists() async throws -> [Card] {
        let epoch: Int = auth?.epoch ?? -1
        let cards = try await YTMClient.shared.editablePlaylists()
        playlistCache = (epoch, cards)
        return cards
    }

    /// Adds `track` to `playlistId`. `.alreadyThere` (with `.ask`) leaves the choice to the
    /// picker; the other results are said in a toast here.
    func add(_ track: Track, to playlistId: String, title: String, duplicates: YTMClient.DuplicatePolicy) async throws -> YTMClient.PlaylistAddResult {
        let result = try await YTMClient.shared.addToPlaylist(playlistId, videoId: track.id, duplicates: duplicates)
        if case .added = result {
            toasts?.show("Added to “\(title)”", icon: "text.badge.plus")
        }
        return result
    }

    /// Makes a private playlist named `title` holding `track`.
    func createPlaylist(_ title: String, with track: Track) async throws {
        _ = try await YTMClient.shared.createPlaylist(title: title, videoIds: [track.id])
        playlistCache = nil
        let shown = title.trimmingCharacters(in: .whitespacesAndNewlines)
        toasts?.show("Added to new playlist “\(shown)”", icon: "text.badge.plus")
    }

    /// Takes `track` (a row of the playlist, with its entry id) out of `playlistId`.
    func remove(_ track: Track, fromPlaylist playlistId: String) async -> SongActionOutcome {
        guard requireSignIn("edit playlists") else { return .needsSignIn }
        do {
            try await YTMClient.shared.removeFromPlaylist(playlistId, track: track)
            toasts?.show("Removed from playlist", icon: "minus.circle")
            return .done
        } catch {
            failure("Couldn't remove “\(track.title)”", error)
            return .failed
        }
    }

    // MARK: Radio

    /// Plays `track` followed by songs like it (YouTube Music's radio for it), replacing the
    /// queue. Nothing happens if another song was started while the radio loaded.
    func startRadio(_ track: Track) async -> SongActionOutcome {
        guard let player else { return .skipped }
        let playingBefore: String? = player.current?.id
        do {
            let songs = try await YTMClient.shared.radio(for: track.id)
            guard player.current?.id == playingBefore else { return .skipped }
            let rest: [Track] = songs.filter { $0.id != track.id }
            player.playCollection([track] + rest, shuffled: false)
            toasts?.show("Radio: songs like “\(track.title)”", icon: "dot.radiowaves.left.and.right")
            return .done
        } catch {
            if isCancellation(error) { return .skipped }
            failure("Couldn't start the radio", error)
            return .failed
        }
    }

    // MARK: Pages

    /// Opens an artist's or album's page on the tab in front (Home when that is Settings).
    /// From Now Playing the sheet closes first, and the page is pushed once it is gone (a
    /// push while the sheet still animates away can be dropped).
    func open(_ route: Route) {
        guard let nav, let ui else { return }
        let fromSheet: Bool = player?.showNowPlaying ?? false
        if fromSheet { player?.showNowPlaying = false }
        var tab: AppTab = ui.tab
        if nav.path(for: tab) == nil { tab = .home }
        if ui.tab != tab { ui.tab = tab }
        if !fromSheet {
            nav.push(route, on: tab)
            return
        }
        Task { @MainActor [weak nav] in
            try? await Task.sleep(nanoseconds: 450_000_000)
            nav?.push(route, on: tab)
        }
    }

    // MARK: Links

    func copyLink(_ track: Track) {
        guard let url = track.shareURL else { return }
        UIPasteboard.general.url = url
        toasts?.show("Link copied", icon: "link")
    }
}

private struct SongActionCenterKey: EnvironmentKey {
    static let defaultValue: SongActionCenter? = nil
}

extension EnvironmentValues {
    /// The app's song action center. Read from the environment (which doesn't redraw the
    /// view when it publishes) and handed to menus explicitly.
    var songActions: SongActionCenter? {
        get { self[SongActionCenterKey.self] }
        set { self[SongActionCenterKey.self] = newValue }
    }
}
