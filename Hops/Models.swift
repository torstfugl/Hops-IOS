import Foundation

struct Track: Identifiable, Hashable, Codable {
    let id: String            // YouTube video ID
    var title: String
    var artist: String
    var album: String?
    var duration: Double?     // seconds, when the list shows it
    var thumbnail: URL?
    /// The first linked artist's channel ("UC…"), when the list links one. Optional with a
    /// default, so songs saved before it existed still decode and every `Track(...)` call
    /// that leaves it out still compiles.
    var artistId: String? = nil
    /// The album's browse id ("MPREb…"), when the list links one.
    var albumId: String? = nil
    /// This entry's id within a playlist (`playlistItemData.playlistSetVideoId`): what
    /// taking it out of that playlist needs. Only set on a playlist's rows.
    var setVideoId: String? = nil

    var subtitle: String { [artist, album].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " • ") }
}

enum RepeatMode: Int { case off, all, one }

/// A song's playable audio, as the visionOS InnerTube client hands it out.
struct ResolvedStream {
    /// Progressive AAC (itag 140, else 139).
    var progressive: URL?
    /// HLS master playlist, for networks that cut the progressive URL off at 1 MiB.
    var hlsManifest: URL?
    var duration: Double?
}

enum PlaybackError: LocalizedError {
    case refused(String)
    case noStream
    case network(String)

    var errorDescription: String? {
        switch self {
        case .refused(let why): return why
        case .noStream: return "YouTube gave no audio stream for this song."
        case .network(let why): return why
        }
    }
}

/// Why an account action (rating, playlist edit) didn't happen.
enum AccountError: LocalizedError {
    /// Not signed in: the action needs an account.
    case signInRequired
    /// YouTube Music answered, but refused the change.
    case rejected
    /// A new playlist got no id back.
    case noPlaylist
    /// The new playlist's name is empty.
    case emptyTitle
    /// The song has no playlist entry id, so it can't be taken out.
    case notInPlaylist

    var errorDescription: String? {
        switch self {
        case .signInRequired: return "Sign in to do that"
        case .rejected: return "YouTube Music rejected the change."
        case .noPlaylist: return "YouTube Music did not return the new playlist."
        case .emptyTitle: return "Give the playlist a name."
        case .notInPlaylist: return "This song can't be removed from here."
        }
    }
}

/// The account's rating of a song.
enum SongRating: String, Codable, Hashable {
    case like, dislike, indifferent

    /// InnerTube's `likeStatus` ("LIKE", "DISLIKE", "INDIFFERENT").
    init?(status: String?) {
        switch status ?? "" {
        case "LIKE": self = .like
        case "DISLIKE": self = .dislike
        case "INDIFFERENT": self = .indifferent
        default: return nil
        }
    }
}

/// The request was cancelled (its view went away, or a newer request replaced it): nothing
/// went wrong, so there is nothing to show or retry.
func isCancellation(_ error: Error) -> Bool {
    if error is CancellationError { return true }
    return (error as? URLError)?.code == .cancelled
}

/// A network failure that tends to pass in a moment (right after launch, a VPN coming up,
/// a Wi-Fi to cellular handover), worth trying again. Not a timeout: that has waited already.
func isTransient(_ error: Error) -> Bool {
    guard let code = (error as? URLError)?.code else { return false }
    let passing: [URLError.Code] = [.notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed]
    return passing.contains(code)
}

/// What to tell the user when a page couldn't load: plain words for the common network
/// failures, the system's own description otherwise.
func friendlyMessage(_ error: Error) -> String {
    guard let code = (error as? URLError)?.code else { return error.localizedDescription }
    switch code {
    case .notConnectedToInternet, .dataNotAllowed:
        return offlineMessage
    case .networkConnectionLost:
        return "The connection dropped. Try again."
    case .timedOut:
        return "YouTube Music took too long to answer."
    default:
        return error.localizedDescription
    }
}

/// Shown when there is no connection (ErrorView picks a different icon for it).
let offlineMessage = "You're offline."

// MARK: Browsing

/// A page that opens (songs play instead).
enum Route: Hashable, Codable {
    case album(String)
    case playlist(String)
    case artist(String)
    case library(LibraryKind)
    /// The downloaded songs (a page of the app itself, no link to share).
    case downloads
}

/// The lists under Library once signed in.
enum LibraryKind: Hashable, Codable {
    /// Liked songs is Liked Music ("LM"); saved songs is Library › Songs on the website
    /// (liked songs and those of saved albums and playlists: "Saved" on the desktop).
    case likedSongs, savedSongs, playlists, albums, artists, history

    var title: String {
        switch self {
        case .likedSongs: return "Liked songs"
        case .savedSongs: return "Saved songs"
        case .playlists: return "Playlists"
        case .albums: return "Albums"
        case .artists: return "Artists"
        case .history: return "History"
        }
    }

    var icon: String {
        switch self {
        case .likedSongs: return "heart.fill"
        case .savedSongs: return "music.note"
        case .playlists: return "music.note.list"
        case .albums: return "square.stack"
        case .artists: return "music.mic"
        case .history: return "clock.arrow.circlepath"
        }
    }
}

/// A square (or round, for artists) card in a shelf.
struct Card: Hashable, Codable {
    enum Kind: Hashable, Codable {
        case song(Track)
        case route(Route)
    }
    var title: String
    var subtitle: String
    var thumbnail: URL?
    var kind: Kind
    var round = false
}

/// A titled row on Home or an artist page: cards, or songs shown in columns.
struct Shelf: Identifiable, Codable {
    let id = UUID()
    var title: String
    var strapline: String?
    var cards: [Card] = []
    var songs: [Track] = []
    var rows = 4

    /// Everything but `id`: a shelf read back from disk gets a new one.
    private enum CodingKeys: String, CodingKey {
        case title, strapline, cards, songs, rows
    }
}

struct Chip: Hashable, Codable {
    var title: String
    var params: String?
    var selected: Bool
}

/// Codable: the last Home feed is kept on disk (HomeCache).
struct HomePage: Codable {
    var chips: [Chip]
    var shelves: [Shelf]
    var continuation: String?
}

/// An album or a playlist, with its songs.
struct MusicCollection {
    var id: String
    var isAlbum: Bool
    var title: String
    var subtitle: String
    var description: String?
    var thumbnail: URL?
    var tracks: [Track]
}

struct ArtistPage {
    var name: String
    var banner: URL?
    var description: String?
    var top: [Track]
    var shelves: [Shelf]
}


// MARK: Search

enum SearchRow {
    case track(Track)
    case card(Card)
}

extension SearchRow {
    /// What the row stands for (the song, or the page it opens): the same song or page found
    /// twice has the same key, so a list keeps it once and keeps its identity while it grows.
    var key: String {
        switch self {
        case .track(let t):
            return "song:" + t.id
        case .card(let c):
            switch c.kind {
            case .song(let t): return "song:" + t.id
            case .route(let r): return "page:" + String(describing: r)
            }
        }
    }

    var track: Track? {
        if case .track(let t) = self { return t }
        if case .card(let c) = self, case .song(let t) = c.kind { return t }
        return nil
    }

    var card: Card? {
        if case .card(let c) = self { return c }
        return nil
    }
}

/// The filters over music.youtube.com's search results, with the `params` its chips send
/// (the desktop's `Filter` in src/ytm.rs).
enum SearchFilter: CaseIterable, Hashable {
    case all, songs, videos, albums, artists, playlists, community

    /// The chip's name.
    var title: String {
        switch self {
        case .all: return "All"
        case .songs: return "Songs"
        case .videos: return "Videos"
        case .albums: return "Albums"
        case .artists: return "Artists"
        case .playlists: return "Featured playlists"
        case .community: return "Community playlists"
        }
    }

    var params: String? {
        switch self {
        case .all: return nil
        case .songs: return "EgWKAQIIAWoQEAMQBBAJEAoQBRAREBAQFQ%3D%3D"
        case .videos: return "EgWKAQIQAWoQEAMQBBAJEAoQBRAREBAQFQ%3D%3D"
        case .albums: return "EgWKAQIYAWoQEAMQBBAJEAoQBRAREBAQFQ%3D%3D"
        case .artists: return "EgWKAQIgAWoQEAMQBBAJEAoQBRAREBAQFQ%3D%3D"
        // Playlists made by YouTube Music itself.
        case .playlists: return "EgeKAQQoADgBahIQAxAEEAkQDhAKEAUQERAQEBU%3D"
        // Playlists made by its listeners.
        case .community: return "EgeKAQQoAEABahIQAxAEEAkQDhAKEAUQERAQEBU%3D"
        }
    }

    /// Lists of songs (they play), rather than of pages (they open).
    var isSongs: Bool { self == .songs || self == .videos }
}

/// "Showing results for …" (YouTube Music searched for the corrected words) or "Did you
/// mean …" (it searched for what was typed, and suggests the corrected words).
struct SearchCorrection: Hashable {
    var query: String
    var applied: Bool
}

/// One page of a search: its rows, and the token for the next page (nil at the end).
struct SearchPage {
    var rows: [SearchRow] = []
    var continuation: String?
    var correction: SearchCorrection?

    var tracks: [Track] { rows.compactMap { $0.track } }
    var cards: [Card] { rows.compactMap { $0.card } }
}

/// The "Top result" of an unfiltered search, and the songs or pages its card lists under it.
struct SearchTopResult {
    var top: SearchRow?
    var related: [SearchRow] = []
    /// Every row of the unfiltered answer, for when the filtered searches fail.
    var rows: [SearchRow] = []
    var correction: SearchCorrection?
}

/// What a search finds, laid out as the desktop's search page: songs, videos, albums,
/// artists and playlists, each the first page of its own filtered search (so each holds as
/// many as YouTube Music lists for that filter, with the token for more), and the top result.
struct SearchResults {
    var query: String
    var top: SearchRow?
    var related: [SearchRow] = []
    var songs = SearchPage()
    var videos = SearchPage()
    var albums = SearchPage()
    var artists = SearchPage()
    var playlists = SearchPage()
    var community = SearchPage()
    var correction: SearchCorrection?
    /// The filters whose search failed: their See all asks again rather than showing nothing.
    var failed: Set<SearchFilter> = []

    var isEmpty: Bool {
        top == nil && songs.rows.isEmpty && videos.rows.isEmpty && albums.rows.isEmpty
            && artists.rows.isEmpty && playlists.rows.isEmpty && community.rows.isEmpty
    }

    /// The first page of a filter's search, as this search already holds it.
    func page(for filter: SearchFilter) -> SearchPage? {
        if failed.contains(filter) { return nil }
        switch filter {
        case .all: return nil
        case .songs: return songs
        case .videos: return videos
        case .albums: return albums
        case .artists: return artists
        case .playlists: return playlists
        case .community: return community
        }
    }

    /// Singles and EPs, which the Albums filter lists among the albums.
    static func isSingle(_ c: Card) -> Bool {
        let kind = c.subtitle.components(separatedBy: " • ").first ?? ""
        return kind == "Single" || kind == "EP"
    }
}

/// A search term to complete what is typed: a past search of the account, or a suggestion.
struct SearchTerm: Hashable {
    var text: String
    var fromHistory: Bool
}

/// What music.youtube.com offers under the field while typing: search terms, and the songs,
/// artists and albums the words most likely mean.
struct SearchSuggestions {
    var terms: [SearchTerm] = []
    var hits: [SearchRow] = []

    var isEmpty: Bool { terms.isEmpty && hits.isEmpty }
}
