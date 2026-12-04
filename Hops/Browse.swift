import Foundation

/// Home, album, playlist, artist and search pages: parsing ported from the desktop app's
/// src/ytm.rs (`parse_home`, `shelf`, `two_row`, `parse_album`, `parse_playlist`,
/// `parse_artist`, `list_card`).
extension YTMClient {
    // MARK: Endpoints

    func home(params: String?) async throws -> HomePage {
        var body: [String: Any] = ["browseId": "FEmusic_home"]
        if let params { body["params"] = params }
        let v = try await webCall("browse", body)
        let sec = v["contents"]["singleColumnBrowseResultsRenderer"]["tabs"][0]["tabRenderer"]["content"]["sectionListRenderer"]
        let chips: [Chip] = sec["header"]["chipCloudRenderer"]["chips"].array.compactMap { entry in
            let c = entry["chipCloudChipRenderer"]
            let title = c["text"].text
            if title.isEmpty || title == "Podcasts" { return nil }
            let selected = c["isSelected"].bool ?? false
            let ep = selected ? c["onDeselectedCommand"] : c["navigationEndpoint"]
            return Chip(title: title, params: ep["browseEndpoint"]["params"].string, selected: selected)
        }
        return HomePage(chips: chips, shelves: sec["contents"].array.compactMap { Self.shelf($0) }, continuation: Self.continuation(sec))
    }

    func homeMore(_ token: String) async throws -> HomePage {
        let v = try await webCall("browse", ["continuation": token])
        let sec = v["continuationContents"]["sectionListContinuation"]
        return HomePage(chips: [], shelves: sec["contents"].array.compactMap { Self.shelf($0) }, continuation: Self.continuation(sec))
    }

    func album(_ id: String) async throws -> MusicCollection {
        let v = try await webCall("browse", ["browseId": id])
        guard let parsed = Self.collection(v, id: id, isAlbum: true) else {
            throw PlaybackError.network("YouTube Music returned an empty album.")
        }
        return parsed.0
    }

    /// How many songs of playlist `id` to read. A mix ("RD…") continues without end, so it
    /// stops at 500 (as the desktop does); other lists end, and are read up to 5,000 songs
    /// (Liked Music included), which keeps a huge list's memory and requests in bounds.
    static func playlistLimit(_ id: String) -> Int {
        let bare: String = id.hasPrefix("VL") ? String(id.dropFirst(2)) : id
        return bare.hasPrefix("RD") ? 500 : 5000
    }

    /// A playlist's header and first page (about 100 songs), and the next page's token.
    /// `signedIn` (an account's own list, Liked Music): an expired sign-in says so, rather
    /// than reading as an empty playlist.
    func playlistStart(_ id: String, signedIn: Bool = false) async throws -> (MusicCollection, String?) {
        let browse = id.hasPrefix("VL") ? id : "VL" + id
        let v = try await webCall("browse", ["browseId": browse], signedIn: signedIn)
        guard let parsed = Self.collection(v, id: id, isAlbum: false) else {
            throw PlaybackError.network("YouTube Music returned an empty playlist.")
        }
        return parsed
    }

    /// A playlist with up to `limit` songs (by default `playlistLimit(id)`). It pages 100 at
    /// a time; a later page that fails keeps the songs read so far.
    func playlist(_ id: String, limit: Int? = nil) async throws -> MusicCollection {
        let (first, token) = try await playlistStart(id)
        var c = first
        let cap: Int = limit ?? Self.playlistLimit(id)
        var next: String? = token
        var seen = Set<String>()
        while c.tracks.count < cap, let t = next, seen.insert(t).inserted {
            guard let (songs, after) = try await playlistPage(t), !songs.isEmpty else { break }
            c.tracks.append(contentsOf: songs)
            next = after
        }
        if c.tracks.count > cap { c.tracks.removeLast(c.tracks.count - cap) }
        return c
    }

    /// A playlist page after the first (`continuePage`), nil when it failed: the pages read
    /// so far are kept. A cancellation is passed on.
    func playlistPage(_ token: String) async throws -> ([Track], String?)? {
        try await laterPage({ try await self.continuePage(token) })
    }

    /// The next page of a playlist-like list: its songs and the token for the one after.
    func continuePage(_ token: String) async throws -> ([Track], String?) {
        let more = try await webCall("browse", ["continuation": token])
        let appended = more["onResponseReceivedActions"][0]["appendContinuationItemsAction"]["continuationItems"].array
        var rows = appended
        var next: String?
        if appended.isEmpty {
            let cont = more["continuationContents"]
            let shelf = cont["musicPlaylistShelfContinuation"].exists ? cont["musicPlaylistShelfContinuation"] : cont["musicShelfContinuation"]
            rows = shelf["contents"].array
            next = Self.itemToken(rows) ?? Self.continuation(shelf)
        } else {
            next = Self.itemToken(rows)
        }
        return (rows.compactMap { Self.listItem($0["musicResponsiveListItemRenderer"]) }, next)
    }

    func artist(_ id: String) async throws -> ArtistPage {
        let v = try await webCall("browse", ["browseId": id])
        guard var page = Self.artistPage(v) else { throw PlaybackError.network("YouTube Music returned an empty artist page.") }
        // The top songs are this artist's, when their rows don't link one.
        let own = id.hasPrefix("MPLA") ? String(id.dropFirst(4)) : id
        for i in page.top.indices where page.top[i].artistId == nil {
            page.top[i].artistId = own
        }
        return page
    }

    /// Search terms and likely matches for what is typed so far (signed in, the account's own
    /// matching past searches come first).
    func suggestions(_ input: String) async throws -> [String] {
        try await searchSuggestions(input).terms.map { $0.text }
    }

    // MARK: Parsing

    static func continuation(_ sec: JSON) -> String? {
        sec["continuations"][0]["nextContinuationData"]["continuation"].string
    }

    static func itemToken(_ items: [JSON]) -> String? {
        items.compactMap { $0["continuationItemRenderer"]["continuationEndpoint"]["continuationCommand"]["token"].string }.first
    }

    static func pageType(_ nav: JSON) -> String? {
        nav["browseEndpoint"]["browseEndpointContextSupportedConfigs"]["browseEndpointContextMusicConfig"]["pageType"].string
    }

    /// The page a browse endpoint opens.
    static func route(_ nav: JSON) -> Route? {
        guard let id = nav["browseEndpoint"]["browseId"].string else { return nil }
        switch pageType(nav) ?? "" {
        case "MUSIC_PAGE_TYPE_ALBUM", "MUSIC_PAGE_TYPE_AUDIOBOOK": return .album(id)
        case "MUSIC_PAGE_TYPE_ARTIST", "MUSIC_PAGE_TYPE_USER_CHANNEL": return .artist(id)
        // An artist's songs in your library ("MPLA" and their channel): their own page opens.
        case "MUSIC_PAGE_TYPE_LIBRARY_ARTIST": return .artist(id.hasPrefix("MPLA") ? String(id.dropFirst(4)) : id)
        case "MUSIC_PAGE_TYPE_PLAYLIST": return .playlist(id.hasPrefix("VL") ? String(id.dropFirst(2)) : id)
        default: return nil
        }
    }

    /// Names of the linked artists in a line of text.
    static func artistNames(_ text: JSON) -> String {
        let names: [String] = text["runs"].array.compactMap { r in
            let kind = pageType(r["navigationEndpoint"]) ?? ""
            guard kind == "MUSIC_PAGE_TYPE_ARTIST" || kind == "MUSIC_PAGE_TYPE_USER_CHANNEL" else { return nil }
            return r["text"].string
        }
        return names.joined(separator: ", ")
    }

    static func nonEmpty(_ s: String) -> String? { s.isEmpty ? nil : s }

    static func shelf(_ s: JSON) -> Shelf? {
        let r = s["musicCarouselShelfRenderer"]
        guard r.exists else { return nil }
        let h = r["header"]["musicCarouselShelfBasicHeaderRenderer"]
        let title = h["title"].text
        guard !title.isEmpty else { return nil }
        let items = r["contents"].array
        let strap = nonEmpty(h["strapline"].text)
        if items.contains(where: { $0["musicResponsiveListItemRenderer"].exists }) {
            let tracks = items.compactMap { listItem($0["musicResponsiveListItemRenderer"]) }
            guard !tracks.isEmpty else { return nil }
            let rows = Int(r["numItemsPerColumn"].string ?? "") ?? 4
            return Shelf(title: title, strapline: strap, songs: tracks, rows: max(rows, 1))
        }
        let cards = items.compactMap { twoRow($0["musicTwoRowItemRenderer"]) }
        guard !cards.isEmpty else { return nil }
        return Shelf(title: title, strapline: strap, cards: cards)
    }

    static func twoRow(_ r: JSON) -> Card? {
        let title = r["title"].text
        guard !title.isEmpty else { return nil }
        let subtitle = r["subtitle"].text
        let thumb = thumbnail(r["thumbnailRenderer"]["musicThumbnailRenderer"]["thumbnail"]["thumbnails"])
        let nav = r["navigationEndpoint"]
        if let vid = nav["watchEndpoint"]["videoId"].string {
            var artist = artistNames(r["subtitle"])
            if artist.isEmpty {
                var parts = subtitle.components(separatedBy: " • ")
                if let f = parts.first, f == "Song" || f == "Video" { parts.removeFirst() }
                artist = parts.first ?? ""
            }
            let subtitleRuns = r["subtitle"]["runs"].array
            let track = Track(
                id: vid, title: title, artist: artist, album: nil, duration: nil, thumbnail: thumb,
                artistId: linkedArtistId(subtitleRuns), albumId: linkedAlbumId(subtitleRuns)
            )
            return Card(title: title, subtitle: subtitle, thumbnail: thumb, kind: .song(track))
        }
        if let pl = nav["watchPlaylistEndpoint"]["playlistId"].string {
            return Card(title: title, subtitle: subtitle, thumbnail: thumb, kind: .route(.playlist(pl)))
        }
        guard let route = route(nav) else { return nil }
        var round = false
        if case .artist = route { round = true }
        return Card(title: title, subtitle: subtitle, thumbnail: thumb, kind: .route(route), round: round)
    }

    /// A search row: a page card (album, artist, playlist) or a song.
    static func searchRow(_ r: JSON) -> SearchRow? {
        guard r.exists else { return nil }
        if let route = route(r["navigationEndpoint"]) {
            let cols = r["flexColumns"].array
            guard let first = cols.first else { return nil }
            let title = first["musicResponsiveListItemFlexColumnRenderer"]["text"].text
            guard !title.isEmpty else { return nil }
            var parts: [String] = []
            if cols.count > 1 { parts = splitOnBullet(cols[1]["musicResponsiveListItemFlexColumnRenderer"]["text"].runs) }
            var round = false
            var fallback = "Playlist"
            switch route {
            case .artist: round = true; fallback = "Artist"
            case .album: fallback = "Album"
            case .playlist, .library, .downloads: break
            }
            let subtitle = parts.isEmpty ? fallback : parts.joined(separator: " • ")
            let thumb = thumbnail(r["thumbnail"]["musicThumbnailRenderer"]["thumbnail"]["thumbnails"])
            return .card(Card(title: title, subtitle: subtitle, thumbnail: thumb, kind: .route(route), round: round))
        }
        if let t = listItem(r) { return .track(t) }
        return nil
    }

    /// The "Top result" card of an unfiltered search.
    static func topResult(_ c: JSON) -> SearchRow? {
        let title = c["title"].text
        guard !title.isEmpty else { return nil }
        var nav = c["title"]["runs"][0]["navigationEndpoint"]
        // Some cards link the whole card rather than its title.
        if !nav.exists { nav = c["onTap"] }
        let thumb = thumbnail(c["thumbnail"]["musicThumbnailRenderer"]["thumbnail"]["thumbnails"])
        var parts = splitOnBullet(c["subtitle"].runs)
        if !parts.isEmpty { parts.removeFirst() }
        if let vid = nav["watchEndpoint"]["videoId"].string {
            var duration: Double?
            if let last = parts.last, looksLikeDuration(last) { duration = parseDuration(last); parts.removeLast() }
            // A count ("1.2B plays", "800M views") where an album would be is no album.
            if parts.count > 1, isCount(parts[parts.count - 1]) { parts.removeLast() }
            let subtitleRuns = c["subtitle"]["runs"].array
            let track = Track(
                id: vid, title: title, artist: parts.first ?? "", album: parts.count > 1 ? parts[1] : nil,
                duration: duration, thumbnail: thumb,
                artistId: linkedArtistId(subtitleRuns), albumId: linkedAlbumId(subtitleRuns)
            )
            return .track(track)
        }
        guard let route = route(nav) else { return nil }
        var round = false
        if case .artist = route { round = true }
        return .card(Card(title: title, subtitle: parts.joined(separator: " • "), thumbnail: thumb, kind: .route(route), round: round))
    }

    // MARK: Search

    /// One answer of a search, or the next page of one: the rows of its shelves (each found
    /// once) and the token for the page after it. As the desktop's `search_page_rows`: a
    /// first page puts its rows in a `musicShelfRenderer` (a filtered search in just one),
    /// with the next token on the shelf or on a trailing "load more" item; a next page comes
    /// back as that shelf continued, or as items to append with the token on the last one.
    static func parseSearchPage(_ v: JSON) -> SearchPage {
        var items = [JSON]()
        var token: String?
        var correction: SearchCorrection?
        let sections = v["contents"]["tabbedSearchResultsRenderer"]["tabs"][0]["tabRenderer"]["content"]["sectionListRenderer"]["contents"].array
        if !sections.isEmpty {
            for s in sections {
                if correction == nil { correction = searchCorrection(s) }
                let shelf = s["musicShelfRenderer"]
                guard shelf.exists else { continue }
                let rows = shelf["contents"].array
                items.append(contentsOf: rows)
                if token == nil { token = continuation(shelf) ?? itemToken(rows) }
            }
        } else {
            let appended = v["onResponseReceivedActions"][0]["appendContinuationItemsAction"]["continuationItems"].array
            let shelf = v["continuationContents"]["musicShelfContinuation"]
            if !appended.isEmpty {
                items = appended
                token = itemToken(appended)
            } else if shelf.exists {
                items = shelf["contents"].array
                token = continuation(shelf) ?? itemToken(items)
            } else {
                // A continuation of a whole section list.
                let sec = v["continuationContents"]["sectionListContinuation"]
                for s in sec["contents"].array {
                    let inner = s["musicShelfRenderer"]
                    let rows = inner["contents"].array
                    items.append(contentsOf: rows)
                    if token == nil { token = continuation(inner) ?? itemToken(rows) }
                }
                if token == nil { token = continuation(sec) }
            }
        }
        var rows = [SearchRow]()
        var seen = Set<String>()
        for item in items {
            guard let row = searchRow(item["musicResponsiveListItemRenderer"]) else { continue }
            if seen.insert(row.key).inserted { rows.append(row) }
        }
        return SearchPage(rows: rows, continuation: token, correction: correction)
    }

    /// The top result of an unfiltered search (its `musicCardShelfRenderer`), with the rows
    /// its card lists under it, and every other row of the answer.
    static func parseSearchTop(_ v: JSON) -> SearchTopResult {
        var out = SearchTopResult()
        let page = parseSearchPage(v)
        out.rows = page.rows
        out.correction = page.correction
        let sections = v["contents"]["tabbedSearchResultsRenderer"]["tabs"][0]["tabRenderer"]["content"]["sectionListRenderer"]["contents"].array
        for s in sections {
            let card = s["musicCardShelfRenderer"]
            guard card.exists else { continue }
            out.top = topResult(card)
            var seen = Set<String>()
            if let top = out.top { seen.insert(top.key) }
            for item in card["contents"].array {
                guard let row = searchRow(item["musicResponsiveListItemRenderer"]) else { continue }
                if seen.insert(row.key).inserted { out.related.append(row) }
            }
            break
        }
        return out
    }

    /// "Showing results for …" or "Did you mean …" at the top of a search's answer.
    static func searchCorrection(_ section: JSON) -> SearchCorrection? {
        for item in section["itemSectionRenderer"]["contents"].array {
            let showing = item["showingResultsForRenderer"]
            if showing.exists {
                let q = showing["correctedQueryEndpoint"]["searchEndpoint"]["query"].string ?? showing["correctedQuery"].text
                if !q.isEmpty { return SearchCorrection(query: q, applied: true) }
            }
            let mean = item["didYouMeanRenderer"]
            if mean.exists {
                let q = mean["correctedQueryEndpoint"]["searchEndpoint"]["query"].string ?? mean["correctedQuery"].text
                if !q.isEmpty { return SearchCorrection(query: q, applied: false) }
            }
        }
        return nil
    }

    /// The answer of `music/get_search_suggestions`: search terms (past searches of the
    /// account first, signed in), and rows for the songs, artists and albums they likely mean.
    static func parseSuggestions(_ v: JSON) -> SearchSuggestions {
        var out = SearchSuggestions()
        var seenTerms = Set<String>()
        var seenHits = Set<String>()
        for section in v["contents"].array {
            for item in section["searchSuggestionsSectionRenderer"]["contents"].array {
                let past = item["historySuggestionRenderer"]
                let term = past.exists ? past : item["searchSuggestionRenderer"]
                if term.exists {
                    let t = term["suggestion"].text
                    if !t.isEmpty, seenTerms.insert(t.lowercased()).inserted {
                        out.terms.append(SearchTerm(text: t, fromHistory: past.exists))
                    }
                    continue
                }
                if let row = searchRow(item["musicResponsiveListItemRenderer"]), seenHits.insert(row.key).inserted {
                    out.hits.append(row)
                }
            }
        }
        return out
    }

    /// An album's or playlist's header and first page of songs, and the next page's token.
    static func collection(_ v: JSON, id: String, isAlbum: Bool) -> (MusicCollection, String?)? {
        let two = v["contents"]["twoColumnBrowseResultsRenderer"]
        let first = two["tabs"][0]["tabRenderer"]["content"]["sectionListRenderer"]["contents"][0]
        var h = first["musicResponsiveHeaderRenderer"]
        if !h.exists { h = first["musicEditablePlaylistDetailHeaderRenderer"]["header"]["musicResponsiveHeaderRenderer"] }
        guard h.exists else { return nil }
        let title = h["title"].text
        guard !title.isEmpty else { return nil }

        var thumb = thumbnail(h["thumbnail"]["musicThumbnailRenderer"]["thumbnail"]["thumbnails"])
        if thumb == nil { thumb = thumbnail(h["thumbnail"]["croppedSquareThumbnailRenderer"]["thumbnail"]["thumbnails"]) }

        let linked: [String] = h["straplineTextOne"]["runs"].array.compactMap { r in
            guard r["navigationEndpoint"]["browseEndpoint"]["browseId"].exists else { return nil }
            return r["text"].string
        }
        let names = linked.isEmpty ? h["straplineTextOne"].text : linked.joined(separator: ", ")
        // The album's artist page: the first linked strapline run.
        let straplineRuns = h["straplineTextOne"]["runs"].array
        let ownerId = linkedArtistId(straplineRuns)

        var subtitle: String
        if isAlbum {
            let words = h["subtitle"].runs.map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0 != "•" && !$0.isEmpty }
            let kind = words.first ?? "Album"
            let year = words.reversed().first { $0.count == 4 && Int($0) != nil }
            subtitle = [kind, names, year ?? ""].filter { !$0.isEmpty }.joined(separator: " • ")
        } else {
            let owner = h["facepile"]["avatarStackViewModel"]["text"]["content"].string ?? names
            subtitle = [owner, h["secondSubtitle"].text].filter { !$0.isEmpty }.joined(separator: " • ")
        }

        // Rows: an album's songs sit in one or more shelves; a playlist's in the first section
        // only (as src/ytm.rs reads it), so an empty playlist doesn't take a later suggestions
        // shelf for its songs.
        var rows = [JSON]()
        var token: String?
        let sections = two["secondaryContents"]["sectionListRenderer"]["contents"].array
        let songSections = isAlbum ? sections : Array(sections.prefix(1))
        for section in songSections {
            let playlistShelf = section["musicPlaylistShelfRenderer"]
            let shelf = playlistShelf.exists ? playlistShelf : section["musicShelfRenderer"]
            guard shelf.exists else { continue }
            let items = shelf["contents"].array
            rows.append(contentsOf: items)
            token = token ?? itemToken(items) ?? continuation(shelf)
        }
        var tracks = rows.compactMap { listItem($0["musicResponsiveListItemRenderer"]) }
        if isAlbum {
            for i in tracks.indices {
                if tracks[i].thumbnail == nil { tracks[i].thumbnail = thumb }
                if tracks[i].artist.isEmpty { tracks[i].artist = names }
                if tracks[i].album == nil { tracks[i].album = title }
                if tracks[i].albumId == nil { tracks[i].albumId = id }
                if tracks[i].artistId == nil { tracks[i].artistId = ownerId }
            }
        }
        let c = MusicCollection(
            id: id, isAlbum: isAlbum, title: title, subtitle: subtitle,
            description: nonEmpty(h["description"]["musicDescriptionShelfRenderer"]["description"].text),
            thumbnail: thumb, tracks: tracks
        )
        return (c, token)
    }

    static func artistPage(_ v: JSON) -> ArtistPage? {
        var h = v["header"]["musicImmersiveHeaderRenderer"]
        if !h.exists { h = v["header"]["musicVisualHeaderRenderer"] }
        guard h.exists else { return nil }
        let name = h["title"].text
        guard !name.isEmpty else { return nil }
        var page = ArtistPage(
            name: name,
            banner: thumbnail(h["thumbnail"]["musicThumbnailRenderer"]["thumbnail"]["thumbnails"]),
            description: nonEmpty(h["description"].text), top: [], shelves: []
        )
        let sections = v["contents"]["singleColumnBrowseResultsRenderer"]["tabs"][0]["tabRenderer"]["content"]["sectionListRenderer"]["contents"].array
        for s in sections {
            let shelf = s["musicShelfRenderer"]
            if shelf.exists, page.top.isEmpty {
                page.top = shelf["contents"].array.compactMap { listItem($0["musicResponsiveListItemRenderer"]) }
                continue
            }
            if page.description == nil { page.description = nonEmpty(s["musicDescriptionShelfRenderer"]["description"].text) }
            if let sh = Self.shelf(s) {
                // "From your library" needs a sign-in; its cards link to MPLA pages anyway.
                page.shelves.append(sh)
            }
        }
        return page
    }
}

extension YTMClient {
    /// YouTube Music's own Lyrics tab, as plain text. Nil when the song has none.
    func youtubeLyrics(_ videoId: String) async throws -> String? {
        let watch = try await webCall("next", ["videoId": videoId])
        let tabs = watch["contents"]["singleColumnMusicWatchNextResultsRenderer"]["tabbedRenderer"]["watchNextTabbedResultsRenderer"]["tabs"].array
        let ids = tabs.compactMap { $0["tabRenderer"]["endpoint"]["browseEndpoint"]["browseId"].string }
        guard let id = ids.first(where: { $0.hasPrefix("MPLY") }) else { return nil }
        let page = try await webCall("browse", ["browseId": id])
        let text = page["contents"]["sectionListRenderer"]["contents"].array
            .flatMap { $0["musicDescriptionShelfRenderer"]["description"]["runs"].array }
            .compactMap { $0["text"].string }
            .joined()
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }
}
