import Foundation

/// YouTube Music's InnerTube API, ported from the desktop app (src/ytmapi.rs for the
/// web client, src/innertube.rs for the visionOS player that gives plain stream URLs).
actor YTMClient {
    /// When each song was last liked or disliked here (a counter, not a time), so unliking a
    /// song never takes away a like made after it began.
    var likeMarks: [String: Int] = [:]
    var likeClock = 0
    static let shared = YTMClient()

    private let origin = "https://music.youtube.com"
    private let consent = "SOCS=CAISAiAD"
    private let webUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36"
    private let playerUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"

    private var version = "1.20261006.10.00"
    private var visitor = ""
    private var bootstrappedAt: Date?
    private let http: URLSession

    private var session: Session?
    private var onSessionChanged: (@Sendable (Session) -> Void)?
    private var onSignedOut: (@Sendable () -> Void)?

    init() {
        let c = URLSessionConfiguration.default
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        // Fail rather than wait when offline (no waitsForConnectivity): a try gives up after
        // 15 s without data (40 s in all, room for a big page on a slow network), and `send`
        // tries again only after quick failures.
        c.timeoutIntervalForRequest = 15
        c.timeoutIntervalForResource = 40
        http = URLSession(configuration: c)
    }

    private static let backoff: [Double] = [0.4, 1.0, 2.5]
    /// Another try only starts this many seconds into a call; with a try that gets no data
    /// giving up after 15 s, a call that fails never takes much more than 20 s.
    private static let retryWindow: Double = 5

    /// One request, tried again a few times when the network fails in a way that passes
    /// (right after launch the network may not be up yet).
    private func send(_ req: URLRequest, resend: Bool = true) async throws -> (Data, URLResponse) {
        let started = Date()
        var attempt = 0
        while true {
            do {
                return try await http.data(for: req)
            } catch {
                // An account write is never sent twice after the connection dropped: the server
                // may already have applied it.
                guard isTransient(error), resend || (error as? URLError)?.code != .networkConnectionLost,
                      attempt < Self.backoff.count, !Task.isCancelled,
                      Date().timeIntervalSince(started) + Self.backoff[attempt] <= Self.retryWindow else { throw error }
                try await Task.sleep(nanoseconds: UInt64(Self.backoff[attempt] * 1_000_000_000))
                attempt += 1
            }
        }
    }

    var userAgentForPlayback: String { playerUA }

    var isSignedIn: Bool { session != nil }

    /// Which account and channel requests act as (nil when signed out): an action that
    /// waits between requests checks it hasn't changed before it goes on.
    var accountKey: String? {
        guard let s = session else { return nil }
        return "\(s.sessionIndex)|\(s.pageId ?? "")|\(s.get("SAPISID") ?? "")"
    }

    func setSession(_ s: Session?) { session = s }

    func setHandlers(changed: @escaping @Sendable (Session) -> Void, signedOut: @escaping @Sendable () -> Void) {
        onSessionChanged = changed
        onSignedOut = signedOut
    }

    /// Check that `cookie` is a signed-in YouTube session and read its account details.
    func makeSession(fromCookie cookie: String) async throws -> Session {
        var req = URLRequest(url: URL(string: "https://www.youtube.com/results?search_query=")!)
        req.setValue(webUA, forHTTPHeaderField: "User-Agent")
        req.setValue(cookie, forHTTPHeaderField: "Cookie")
        let (data, _) = try await send(req)
        let html = String(decoding: data, as: UTF8.self)
        guard html.contains("\"USER_SESSION_ID\":\"") else {
            throw PlaybackError.network("YouTube didn't recognise a signed-in session. Try again.")
        }
        // "<page>||<user>" for a brand channel, "<user>||" for the account's own.
        var pageId: String?
        if let d = between(html, "\"datasyncId\":\"", "\""), let r = d.range(of: "||") {
            let page = String(d[..<r.lowerBound]), user = String(d[r.upperBound...])
            if !user.isEmpty { pageId = page }
        }
        let index = between(html, "\"SESSION_INDEX\":\"", "\"").flatMap { Int($0) } ?? 0
        let visitor = between(html, "\"VISITOR_DATA\":\"", "\"").flatMap { $0.isEmpty ? nil : $0 }
        return Session(cookie: cookie, sessionIndex: index, pageId: pageId, visitorData: visitor)
    }

    /// YouTube answered as signed out.
    private static func loggedOut(_ v: JSON) -> Bool {
        v["responseContext"]["serviceTrackingParams"].array.contains { s in
            s["params"].array.contains { $0["key"].string == "logged_in" && $0["value"].string == "0" }
        }
    }

    // MARK: Session

    /// One bootstrap at a time: a search makes several requests at once, and when the service
    /// pushes back they would each fetch the page again.
    private var bootTask: Task<Void, Error>?

    private func bootstrap(force: Bool = false) async throws {
        if !force, let t = bootstrappedAt, Date().timeIntervalSince(t) < 1800, !visitor.isEmpty { return }
        if let running = bootTask { return try await running.value }
        let task = Task { try await self.doBootstrap() }
        bootTask = task
        defer { bootTask = nil }
        try await task.value
    }

    private func doBootstrap() async throws {
        var req = URLRequest(url: URL(string: origin)!)
        req.setValue(webUA, forHTTPHeaderField: "User-Agent")
        req.setValue(consent, forHTTPHeaderField: "Cookie")
        let (data, resp) = try await send(req)
        let html = String(decoding: data, as: UTF8.self)

        var fromCookie: String?
        if let r = resp as? HTTPURLResponse, let url = r.url {
            var fields = [String: String]()
            for (k, v) in r.allHeaderFields {
                if let k = k as? String, let v = v as? String { fields[k] = v }
            }
            fromCookie = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
                .first { $0.name == "__Secure-YEC" && !$0.value.isEmpty }?.value
        }
        guard let v = fromCookie ?? between(html, "\"VISITOR_DATA\":\"", "\""), !v.isEmpty else {
            throw PlaybackError.network("Couldn't get a YouTube visitor ID.")
        }
        visitor = v
        version = between(html, "\"INNERTUBE_CLIENT_VERSION\":\"", "\"")
            ?? between(html, "\"INNERTUBE_CONTEXT_CLIENT_VERSION\":\"", "\"")
            ?? version
        bootstrappedAt = Date()
    }

    /// `signedIn`: the call only makes sense as the account (ratings, playlist edits), so
    /// it fails with `AccountError.signInRequired` rather than go out signed out.
    func webCall(_ endpoint: String, _ body: [String: Any], retry: Bool = true, signedIn: Bool = false, resend: Bool = true) async throws -> JSON {
        try await bootstrap()
        let signed = session
        if signedIn && signed == nil { throw AccountError.signInRequired }
        let visitorId = signed?.visitorData ?? visitor
        var payload = body
        payload["context"] = [
            "client": [
                "clientName": "WEB_REMIX",
                "clientVersion": version,
                "platform": "DESKTOP",
                "originalUrl": origin,
                "visitorData": visitorId,
                "hl": "en",
                "gl": Locale.current.region?.identifier ?? "US",
                "timeZone": TimeZone.current.identifier,
                "utcOffsetMinutes": TimeZone.current.secondsFromGMT() / 60,
            ],
            "request": ["useSsl": true],
            "user": ["lockedSafetyMode": false],
        ] as [String: Any]

        var req = URLRequest(url: URL(string: "\(origin)/youtubei/v1/\(endpoint)?prettyPrint=false")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(webUA, forHTTPHeaderField: "User-Agent")
        req.setValue(origin, forHTTPHeaderField: "Origin")
        req.setValue(origin, forHTTPHeaderField: "X-Origin")
        req.setValue(origin, forHTTPHeaderField: "Referer")
        req.setValue("67", forHTTPHeaderField: "X-YouTube-Client-Name")
        req.setValue(version, forHTTPHeaderField: "X-YouTube-Client-Version")
        req.setValue(visitorId, forHTTPHeaderField: "X-Goog-Visitor-Id")
        if let s = signed {
            req.setValue(s.cookie, forHTTPHeaderField: "Cookie")
            req.setValue(try s.authorization(origin: origin), forHTTPHeaderField: "Authorization")
            req.setValue(String(s.sessionIndex), forHTTPHeaderField: "X-Goog-AuthUser")
            if let p = s.pageId { req.setValue(p, forHTTPHeaderField: "X-Goog-PageId") }
        } else {
            req.setValue(consent, forHTTPHeaderField: "Cookie")
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, resp) = try await send(req, resend: resend)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if signed != nil, let answer = resp as? HTTPURLResponse, let url = answer.url { keepCookies(from: answer, url: url) }
        guard (200..<300).contains(status), let json = JSON(data: data) else {
            if signed != nil, status == 401 { onSignedOut?() }
            if retry {
                try await bootstrap(force: true)
                return try await webCall(endpoint, body, retry: false, signedIn: signedIn, resend: resend)
            }
            throw PlaybackError.network("YouTube Music answered HTTP \(status).")
        }
        if signed != nil, Self.loggedOut(json) {
            onSignedOut?()
            if signedIn { throw AccountError.signInRequired }
        }
        return json
    }

    /// Take the cookies Google replaced while answering, so the session stays valid.
    private func keepCookies(from response: HTTPURLResponse, url: URL) {
        guard let s = session else { return }
        var fields = [String: String]()
        for (k, v) in response.allHeaderFields {
            if let k = k as? String, let v = v as? String { fields[k] = v }
        }
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
        if let next = s.updated(with: cookies) {
            session = next
            onSessionChanged?(next)
        }
    }

    // MARK: Search and radio

    /// The songs a search finds (its Songs filter's first page).
    func searchSongs(_ query: String) async throws -> [Track] {
        try await searchPage(query, filter: .songs).tracks
    }

    /// One filtered search's first page (an unfiltered one's rows, for `.all`), with the
    /// token for the next. As the desktop's `search_songs_page` / `search_cards`.
    func searchPage(_ query: String, filter: SearchFilter) async throws -> SearchPage {
        var body: [String: Any] = ["query": query]
        if let p = filter.params { body["params"] = p }
        let v = try await webCall("search", body)
        return Self.parseSearchPage(v)
    }

    /// The page after `token` of a filtered search (the desktop's `search_more`).
    func searchMore(_ token: String) async throws -> SearchPage {
        let v = try await webCall("search", ["continuation": token])
        return Self.parseSearchPage(v)
    }

    /// Everything a search finds, as the desktop's search page asks for it: songs, videos,
    /// albums, artists, featured and community playlists, each its own filtered search (a
    /// filtered search lists about 20 where the unfiltered answer lists 3), all at once; and
    /// the unfiltered answer for its top result. One that fails leaves its section empty; the
    /// search fails only when every one of them does.
    func searchAll(_ query: String) async throws -> SearchResults {
        // Once here, so the seven requests don't each fetch the visitor ID.
        try await bootstrap()
        async let topAsk = topAnswer(query)
        async let songsAsk = pageResult(query, .songs)
        async let videosAsk = pageResult(query, .videos)
        async let albumsAsk = pageResult(query, .albums)
        async let artistsAsk = pageResult(query, .artists)
        async let playlistsAsk = pageResult(query, .playlists)
        async let communityAsk = pageResult(query, .community)
        let top = await topAsk
        let songs = await songsAsk
        let videos = await videosAsk
        let albums = await albumsAsk
        let artists = await artistsAsk
        let playlists = await playlistsAsk
        let community = await communityAsk
        try Task.checkCancellation()

        var out = SearchResults(query: query)
        var firstError: Error?
        let asked: [(SearchFilter, Result<SearchPage, Error>)] = [
            (.songs, songs), (.videos, videos), (.albums, albums),
            (.artists, artists), (.playlists, playlists), (.community, community),
        ]
        for (filter, result) in asked {
            var page = SearchPage()
            switch result {
            case .success(let found):
                page = found
            case .failure(let error):
                if firstError == nil { firstError = error }
                out.failed.insert(filter)
            }
            switch filter {
            case .songs: out.songs = page
            case .videos: out.videos = page
            case .albums: out.albums = page
            case .artists: out.artists = page
            case .playlists: out.playlists = page
            case .community:
                // Only playlists, should the answer carry another kind of row too.
                page.rows = page.rows.filter { row in
                    if let c = row.card, case .route(.playlist) = c.kind { return true }
                    return false
                }
                out.community = page
            case .all: break
            }
        }

        switch top {
        case .success(let found):
            out.top = found.top
            out.related = found.related
            out.correction = found.correction
            // The Songs search failed: the unfiltered answer's songs stand in for it.
            if out.failed.contains(.songs) {
                out.songs = SearchPage(rows: found.rows.filter { $0.track != nil }, continuation: nil, correction: nil)
            }
        case .failure(let error):
            if firstError == nil { firstError = error }
        }
        if out.correction == nil { out.correction = out.songs.correction }

        // No top result from YouTube Music: the artist the words name, else the first song
        // (as the desktop picks it).
        if out.top == nil {
            let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let artist = out.artists.cards.first { $0.title.caseInsensitiveCompare(words) == .orderedSame }
            if let artist {
                out.top = .card(artist)
            } else if let first = out.songs.tracks.first {
                out.top = .track(first)
            }
        }

        // Some requests failed and nothing came back: an error with a retry, not "No results".
        if !out.failed.isEmpty, out.top == nil, out.songs.rows.isEmpty, let firstError { throw firstError }
        return out
    }

    private func pageResult(_ query: String, _ filter: SearchFilter) async -> Result<SearchPage, Error> {
        do {
            return .success(try await searchPage(query, filter: filter))
        } catch {
            return .failure(error)
        }
    }

    private func topAnswer(_ query: String) async -> Result<SearchTopResult, Error> {
        do {
            let v = try await webCall("search", ["query": query])
            return .success(Self.parseSearchTop(v))
        } catch {
            return .failure(error)
        }
    }

    /// Search terms and likely matches for what is typed so far.
    func searchSuggestions(_ input: String) async throws -> SearchSuggestions {
        let v = try await webCall("music/get_search_suggestions", ["input": input])
        return Self.parseSuggestions(v)
    }

    /// Songs like `videoId`: YouTube Music's own radio for it (the first one is the song itself).
    func radio(for videoId: String) async throws -> [Track] {
        let v = try await webCall("next", ["videoId": videoId, "playlistId": "RDAMVM" + videoId, "isAudioOnly": true])
        let panel = v["contents"]["singleColumnMusicWatchNextResultsRenderer"]["tabbedRenderer"]["watchNextTabbedResultsRenderer"]["tabs"][0]["tabRenderer"]["content"]["musicQueueRenderer"]["content"]["playlistPanelRenderer"]["contents"]
        return panel.array.compactMap { entry -> Track? in
            var r = entry["playlistPanelVideoRenderer"]
            if !r.exists { r = entry["playlistPanelVideoWrapperRenderer"]["primaryRenderer"]["playlistPanelVideoRenderer"] }
            guard let id = r["videoId"].string else { return nil }
            let byline = r["longBylineText"].runs
            let parts = Self.splitOnBullet(byline)
            let bylineRuns = r["longBylineText"]["runs"].array
            return Track(
                id: id,
                title: r["title"].text,
                artist: parts.first ?? "",
                album: parts.count > 1 && !looksLikeDuration(parts[1]) ? parts[1] : nil,
                duration: parseDuration(r["lengthText"].text),
                thumbnail: Self.thumbnail(r["thumbnail"]["thumbnails"]),
                artistId: Self.linkedArtistId(bylineRuns),
                albumId: Self.linkedAlbumId(bylineRuns)
            )
        }
    }

    // MARK: Playback

    /// The visionOS client: plain URLs, no signature or PO token.
    func resolve(_ videoId: String) async throws -> ResolvedStream {
        try await bootstrap()
        let body: [String: Any] = [
            "context": ["client": [
                "clientName": "VISIONOS",
                "clientVersion": "1.02",
                "deviceMake": "Apple",
                "deviceModel": "RealityDevice17,1",
                "userAgent": playerUA,
                "osName": "visionOS",
                "osVersion": "26.5.23O471",
                "hl": "en",
                "gl": Locale.current.region?.identifier ?? "US",
                "visitorData": visitor,
            ]],
            "videoId": videoId,
            "contentCheckOk": true,
            "racyCheckOk": true,
        ]
        var req = URLRequest(url: URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(playerUA, forHTTPHeaderField: "User-Agent")
        req.setValue("101", forHTTPHeaderField: "X-YouTube-Client-Name")
        req.setValue("1.02", forHTTPHeaderField: "X-YouTube-Client-Version")
        req.setValue(visitor, forHTTPHeaderField: "X-Goog-Visitor-Id")
        req.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await send(req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status), let v = JSON(data: data) else {
            throw PlaybackError.network("YouTube answered HTTP \(status).")
        }
        let play = v["playabilityStatus"]
        if play["status"].string != "OK" {
            throw PlaybackError.refused(play["reason"].string ?? "YouTube won't play this song.")
        }
        let formats = v["streamingData"]["adaptiveFormats"].array
        func format(_ itag: Double) -> JSON? { formats.first { $0["itag"].double == itag } }
        let aac = format(140) ?? format(139)
        let manifest = v["streamingData"]["hlsManifestUrl"].string.flatMap { URL(string: $0) }
        let progressive = aac?["url"].string.flatMap { URL(string: $0) }
        guard progressive != nil || manifest != nil else { throw PlaybackError.noStream }
        let ms = aac?["approxDurationMs"].double
        return ResolvedStream(progressive: progressive, hlsManifest: manifest, duration: ms.map { $0 / 1000 })
    }

    /// The AAC audio rendition (group 234) of an HLS master playlist.
    func hlsAudioPlaylist(_ manifest: URL) async throws -> URL {
        var req = URLRequest(url: manifest)
        req.setValue(playerUA, forHTTPHeaderField: "User-Agent")
        let (data, _) = try await send(req)
        let master = String(decoding: data, as: UTF8.self)
        for line in master.split(separator: "\n") where line.hasPrefix("#EXT-X-MEDIA:") && line.contains("TYPE=AUDIO") && line.contains("GROUP-ID=\"234\"") {
            if let uri = between(String(line), "URI=\"", "\""), let url = URL(string: uri, relativeTo: manifest) {
                return url.absoluteURL
            }
        }
        throw PlaybackError.noStream
    }

    // MARK: Parsing

    static func splitOnBullet(_ runs: [String]) -> [String] {
        var parts = [String](), cur = ""
        for r in runs {
            if r.trimmingCharacters(in: .whitespaces) == "•" { parts.append(cur); cur = "" } else { cur += r }
        }
        parts.append(cur)
        return parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Biggest thumbnail, asked for at 544 px where the URL allows resizing.
    static func thumbnail(_ thumbs: JSON) -> URL? {
        guard var s = thumbs.array.last?["url"].string else { return nil }
        if let r = s.range(of: "=w[0-9]+-h[0-9]+", options: .regularExpression) {
            s.replaceSubrange(r, with: "=w544-h544")
        }
        return URL(string: s)
    }

    /// "12M plays", "1.2M views": a count where a row might hold an album.
    /// A number first, so names such as "Child's Play" or "Point of View" aren't counts.
    static func isCount(_ s: String) -> Bool {
        s.range(of: #"^[\d.,]+[KMB]?\s+(plays?|views?)$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The channel of the first run linking to an artist's page (an artist, a user
    /// channel, or the artist's songs in your library, read as their own page).
    static func linkedArtistId(_ runs: [JSON]) -> String? {
        for run in runs {
            if case .artist(let id)? = route(run["navigationEndpoint"]) { return id }
        }
        return nil
    }

    /// The browse id ("MPREb…") of the first run linking to an album's page.
    static func linkedAlbumId(_ runs: [JSON]) -> String? {
        for run in runs where pageType(run["navigationEndpoint"]) == "MUSIC_PAGE_TYPE_ALBUM" {
            if let id = run["navigationEndpoint"]["browseEndpoint"]["browseId"].string { return id }
        }
        return nil
    }

    static func listItem(_ r: JSON) -> Track? {
        let cols = r["flexColumns"].array
        guard let first = cols.first else { return nil }
        let title = first["musicResponsiveListItemFlexColumnRenderer"]["text"].text
        guard !title.isEmpty else { return nil }
        let id = r["playlistItemData"]["videoId"].string
            ?? first["musicResponsiveListItemFlexColumnRenderer"]["text"]["runs"].array
                .compactMap({ $0["navigationEndpoint"]["watchEndpoint"]["videoId"].string }).first
        guard let id else { return nil }

        // "Artist • Album • 3:22" (the Songs filter leaves out the "Song" label).
        var parts = [String]()
        if cols.count > 1 {
            parts = splitOnBullet(cols[1]["musicResponsiveListItemFlexColumnRenderer"]["text"].runs)
        }
        var duration: Double?
        if let last = parts.last, looksLikeDuration(last) { duration = parseDuration(last); parts.removeLast() }
        if parts.first == "Song" || parts.first == "Video" { parts.removeFirst() }
        // Playlist, album, liked-songs and history rows carry the length in a fixed column.
        if let fixed = r["fixedColumns"][0]["musicResponsiveListItemFixedColumnRenderer"]["text"]["runs"][0]["text"].string,
           looksLikeDuration(fixed) {
            duration = parseDuration(fixed)
        }
        // The album: a run linking to an album page in any column after the title (library and
        // history rows give it a column of its own), else the second part unless it is a count
        // ("12M plays") rather than an album.
        var album: String?
        for column in cols.dropFirst() where album == nil {
            let runs = column["musicResponsiveListItemFlexColumnRenderer"]["text"]["runs"].array
            for run in runs where pageType(run["navigationEndpoint"]) == "MUSIC_PAGE_TYPE_ALBUM" {
                album = run["text"].string
                break
            }
        }
        if album == nil, parts.count > 1, !isCount(parts[1]) { album = parts[1] }
        // The linked artist and album pages, from any column after the title (as the
        // desktop's `list_item` reads its `Link`s): the first artist, the album.
        var laterRuns = [JSON]()
        for column in cols.dropFirst() {
            laterRuns.append(contentsOf: column["musicResponsiveListItemFlexColumnRenderer"]["text"]["runs"].array)
        }
        return Track(
            id: id,
            title: title,
            // Album rows can hold just the plays where the artist would be.
            artist: parts.first.flatMap { isCount($0) ? nil : $0 } ?? "",
            album: album,
            duration: duration,
            thumbnail: thumbnail(r["thumbnail"]["musicThumbnailRenderer"]["thumbnail"]["thumbnails"]),
            artistId: linkedArtistId(laterRuns),
            albumId: linkedAlbumId(laterRuns),
            setVideoId: r["playlistItemData"]["playlistSetVideoId"].string
        )
    }
}
