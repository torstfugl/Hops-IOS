import Foundation

/// The signed-in account's library: ported from src/ytm.rs (`saved_playlists`,
/// `saved_albums`, `subscribed_artists`, `parse_library_songs`, `history`).
extension YTMClient {
    private static let playlistsToken = "4qmFsgIrEhdGRW11c2ljX2xpa2VkX3BsYXlsaXN0cxoQZ2dNR0tnUUlBQkFCb0FZQg%3D%3D"
    private static let albumsToken = "4qmFsgIoEhRGRW11c2ljX2xpa2VkX2FsYnVtcxoQZ2dNR0tnUUlBQkFCb0FZQg%3D%3D"

    func libraryPlaylists() async throws -> [Card] { try await savedGrid(Self.playlistsToken) }
    func libraryAlbums() async throws -> [Card] { try await savedGrid(Self.albumsToken) }

    /// Saved playlists or albums: a library page opened with its fixed continuation token
    /// (how music.youtube.com sorts it by recent activity), then every following page.
    private func savedGrid(_ token: String) async throws -> [Card] {
        try requireSignIn()
        let v = try await webCall("browse", ["continuation": token])
        let sections = v["continuationContents"]["sectionListContinuation"]["contents"].array
        var cards = sections.flatMap { $0["gridRenderer"]["items"].array }.compactMap { Self.twoRow($0["musicTwoRowItemRenderer"]) }
        var next = sections.compactMap { Self.gridNext($0["gridRenderer"]) }.first
        for _ in 0..<30 {
            guard let t = next, let more = try await laterPage({ try await self.webCall("browse", ["continuation": t]) }) else { break }
            let items = more["onResponseReceivedActions"][0]["appendContinuationItemsAction"]["continuationItems"].array
            var page: [JSON]
            if items.isEmpty {
                let grid = more["continuationContents"]["gridContinuation"]
                page = grid["items"].array
                next = Self.gridNext(grid)
            } else {
                page = items
                next = Self.itemToken(items)
            }
            let got = page.compactMap { Self.twoRow($0["musicTwoRowItemRenderer"]) }
            if got.isEmpty { break }
            cards.append(contentsOf: got)
        }
        return cards
    }

    /// The artists the account subscribes to.
    func libraryArtists() async throws -> [Card] {
        try requireSignIn()
        let v = try await webCall("browse", ["browseId": "FEmusic_library_corpus_artists"])
        let sections = v["contents"]["singleColumnBrowseResultsRenderer"]["tabs"][0]["tabRenderer"]["content"]["sectionListRenderer"]["contents"].array
        guard let shelf = sections.map({ $0["musicShelfRenderer"] }).first(where: { $0.exists }) else { return [] }
        func cards(_ rows: [JSON]) -> [Card] {
            rows.compactMap { row -> Card? in
                if case .card(let c)? = Self.searchRow(row["musicResponsiveListItemRenderer"]) { return c }
                return nil
            }
        }
        var rows = shelf["contents"].array
        var out = cards(rows)
        var next = Self.itemToken(rows) ?? Self.continuation(shelf)
        for _ in 0..<20 {
            guard let t = next, let more = try await laterPage({ try await self.webCall("browse", ["continuation": t]) }) else { break }
            let appended = more["onResponseReceivedActions"][0]["appendContinuationItemsAction"]["continuationItems"].array
            if appended.isEmpty {
                let cont = more["continuationContents"]["musicShelfContinuation"]
                rows = cont["contents"].array
                next = Self.itemToken(rows) ?? Self.continuation(cont)
            } else {
                rows = appended
                next = Self.itemToken(rows)
            }
            let got = cards(rows)
            if got.isEmpty { break }
            out.append(contentsOf: got)
        }
        return out
    }

    /// Library › Songs as the website lists it: liked songs and the songs of saved albums.
    func likedSongs() async throws -> MusicCollection {
        try requireSignIn()
        let v = try await webCall("browse", ["browseId": "FEmusic_liked_videos"])
        let sections = v["contents"]["singleColumnBrowseResultsRenderer"]["tabs"][0]["tabRenderer"]["content"]["sectionListRenderer"]["contents"].array
        let shelf = sections.map { $0["musicShelfRenderer"] }.first(where: { $0.exists }) ?? JSON(nil)
        let rows = shelf["contents"].array
        var tracks = rows.compactMap { Self.listItem($0["musicResponsiveListItemRenderer"]) }
        var next = Self.itemToken(rows) ?? Self.continuation(shelf)
        while tracks.count < 2000, let t = next {
            guard let (songs, token) = try await laterPage({ try await self.continuePage(t) }), !songs.isEmpty else { break }
            tracks.append(contentsOf: songs)
            next = token
        }
        return MusicCollection(id: "liked", isAlbum: false, title: "Liked songs", subtitle: "\(tracks.count) songs", description: nil, thumbnail: nil, tracks: tracks)
    }

    /// Recently played, newest first, each song once.
    func history() async throws -> MusicCollection {
        try requireSignIn()
        let v = try await webCall("browse", ["browseId": "FEmusic_history", "params": "oggECgIIAQ%3D%3D"])
        let sections = v["contents"]["singleColumnBrowseResultsRenderer"]["tabs"][0]["tabRenderer"]["content"]["sectionListRenderer"]["contents"].array
        var seen = Set<String>()
        var tracks = [Track]()
        for s in sections {
            for row in s["musicShelfRenderer"]["contents"].array {
                if let t = Self.listItem(row["musicResponsiveListItemRenderer"]), seen.insert(t.id).inserted { tracks.append(t) }
            }
        }
        return MusicCollection(id: "history", isAlbum: false, title: "History", subtitle: "\(tracks.count) songs", description: nil, thumbnail: nil, tracks: tracks)
    }

    /// A page after the first. A failure keeps the pages already read (nil: stop there), but
    /// a cancellation is passed on, so a list cut short isn't taken for the whole of it.
    private func laterPage<T>(_ load: () async throws -> T) async throws -> T? {
        do {
            return try await load()
        } catch {
            if isCancellation(error) || Task.isCancelled { throw error }
            return nil
        }
    }

    private func requireSignIn() throws {
        guard isSignedIn else { throw PlaybackError.network("Sign in to see your library.") }
    }

    static func gridNext(_ grid: JSON) -> String? {
        continuation(grid) ?? itemToken(grid["items"].array)
    }
}
