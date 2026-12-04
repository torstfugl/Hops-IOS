import Foundation

// MARK: Model

struct LyricPart {
    var start: Int      // ms
    var dur: Int
    var text: String
    var bg = false      // background vocals
}

struct LyricLine {
    var start: Int      // ms
    var dur: Int
    var text: String
    /// Empty for line-synced and plain lyrics.
    var parts: [LyricPart] = []
    var agent: String?
}

enum LyricsSync { case none, line, word }

struct Lyrics {
    var lines: [LyricLine]
    var sync: LyricsSync
    /// "Unison", "LRCLib" or "YouTube Music".
    var source: String
    var credit: String?
    /// Lower is preferred, as in the desktop app's provider order.
    var rank: Int

    /// The line being sung at `ms`, or nil before the first.
    func activeIndex(at ms: Int) -> Int? {
        guard sync != .none else { return nil }
        var found: Int?
        for (i, l) in lines.enumerated() {
            if l.start <= ms { found = i } else { break }
        }
        return found
    }
}

// MARK: Parsing (ported from src/lyrics.rs: parse_lrc, parse_ttml, parse_plain)

enum LyricsParse {
    private static let lineStamp = try! NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{1,2}(?:[.:]\d{1,3})?)\]"#)
    private static let wordStamp = try! NSRegularExpression(pattern: #"<(\d{1,3}):(\d{1,2}(?:\.\d{1,3})?)>"#)

    private static func ms(_ minutes: String, _ seconds: String) -> Int {
        let m = Double(minutes) ?? 0
        let s = Double(seconds.replacingOccurrences(of: ":", with: ".")) ?? 0
        return Int((m * 60 + s) * 1000)
    }

    /// Line LRC and enhanced (word-by-word) LRC.
    static func lrc(_ text: String, songMs: Int) -> [LyricLine] {
        var lines = [LyricLine]()
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let ns = line as NSString
            let stamps = lineStamp.matches(in: line, range: NSRange(location: 0, length: ns.length))
            guard !stamps.isEmpty else { continue }
            let times = stamps.map { ms(ns.substring(with: $0.range(at: 1)), ns.substring(with: $0.range(at: 2))) }
            var rest = line
            for m in stamps.reversed() { rest = (rest as NSString).replacingCharacters(in: m.range, with: "") }
            rest = rest.trimmingCharacters(in: .whitespaces)

            var parts = [LyricPart]()
            var plain = rest
            let rns = rest as NSString
            let words = wordStamp.matches(in: rest, range: NSRange(location: 0, length: rns.length))
            if !words.isEmpty {
                for (k, w) in words.enumerated() {
                    let start = ms(rns.substring(with: w.range(at: 1)), rns.substring(with: w.range(at: 2)))
                    let end = k + 1 < words.count ? words[k + 1].range.location : rns.length
                    let from = w.range.location + w.range.length
                    let piece = rns.substring(with: NSRange(location: from, length: max(0, end - from)))
                    if !piece.isEmpty { parts.append(LyricPart(start: start, dur: 0, text: piece)) }
                }
                for k in parts.indices where k + 1 < parts.count { parts[k].dur = max(0, parts[k + 1].start - parts[k].start) }
                plain = parts.map(\.text).joined()
            }
            for t in times {
                lines.append(LyricLine(start: t, dur: 0, text: plain.trimmingCharacters(in: .whitespaces), parts: parts))
            }
        }
        lines.sort { $0.start < $1.start }
        for i in lines.indices {
            let next = i + 1 < lines.count ? lines[i + 1].start : (songMs > lines[i].start ? min(songMs, lines[i].start + 6000) : lines[i].start + 5000)
            lines[i].dur = max(0, next - lines[i].start)
            if let last = lines[i].parts.indices.last, lines[i].parts[last].dur == 0 {
                lines[i].parts[last].dur = max(200, lines[i].start + lines[i].dur - lines[i].parts[last].start)
            }
        }
        return lines
    }

    /// One line per line of text; blank lines (verse breaks) kept, except at either end.
    static func plain(_ text: String) -> [LyricLine] {
        let unified = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var rows = unified.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        while let first = rows.first, first.isEmpty { rows.removeFirst() }
        while let last = rows.last, last.isEmpty { rows.removeLast() }
        return rows.map { LyricLine(start: 0, dur: 0, text: $0) }
    }

    /// TTML time: "1:23.456", "00:01:23.456", "83.456s" or "83.456".
    static func ttmlTime(_ s: String) -> Int {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.hasSuffix("s") { t.removeLast() }
        let p = t.split(separator: ":").map { Double($0) ?? 0 }
        let secs: Double
        switch p.count {
        case 1: secs = p[0]
        case 2: secs = p[0] * 60 + p[1]
        case 3: secs = p[0] * 3600 + p[1] * 60 + p[2]
        default: secs = 0
        }
        return Int((secs * 1000).rounded())
    }

    struct TTML {
        var lines: [LyricLine]
        var wordSynced: Bool
    }

    static func ttml(_ text: String, songMs: Int) -> TTML {
        let p = TTMLParser()
        let parser = XMLParser(data: Data(text.utf8))
        parser.delegate = p
        parser.parse()
        var lines = p.lines
        for i in lines.indices where lines[i].dur <= 0 {
            let until = i + 1 < lines.count ? lines[i + 1].start : songMs
            lines[i].dur = max(0, until - lines[i].start)
        }
        let word = lines.contains { $0.parts.contains { $0.dur > 0 } }
        return TTML(lines: lines, wordSynced: word)
    }
}

private final class TTMLParser: NSObject, XMLParserDelegate {
    var lines = [LyricLine]()

    private struct Span {
        var bg: Bool
        var begin: Int?
        var end: Int?
        var text = ""
    }

    private var inP = false
    private var begin = 0, end = 0
    private var agent: String?
    private var parts = [LyricPart]()
    private var loose = ""
    private var spans = [Span]()
    private var spaceAfterLast = false

    private func local(_ name: String) -> String { name.split(separator: ":").last.map(String.init) ?? name }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes a: [String: String]) {
        switch local(elementName) {
        case "p":
            inP = true
            begin = LyricsParse.ttmlTime(a["begin"] ?? "0")
            end = a["end"].map(LyricsParse.ttmlTime) ?? -1
            agent = a["ttm:agent"]
            parts = []
            loose = ""
            spans = []
            spaceAfterLast = false
        case "span" where inP:
            let bg = (a["ttm:role"] == "x-bg") || (spans.last?.bg ?? false)
            let b = a["begin"].map(LyricsParse.ttmlTime), e = a["end"].map(LyricsParse.ttmlTime)
            if b != nil, spaceAfterLast, let i = parts.indices.last, !parts[i].text.hasSuffix(" ") {
                parts[i].text += " "
            }
            spaceAfterLast = false
            spans.append(Span(bg: bg, begin: b, end: e))
        case "br" where inP:
            loose += " "
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inP else { return }
        // Text outside any timed span (directly in the line, or in an untimed wrapper such as
        // the background-vocals span) separates words: note the space before the next one.
        if spans.last?.begin == nil, !parts.isEmpty, string.contains(where: { $0 == " " || $0 == "\n" }) {
            spaceAfterLast = true
        }
        if spans.isEmpty {
            loose += string
        } else {
            spans[spans.count - 1].text += string
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        switch local(elementName) {
        case "span" where inP:
            guard let s = spans.popLast() else { return }
            if let b = s.begin, !s.text.isEmpty {
                let e = s.end ?? b
                parts.append(LyricPart(start: b, dur: max(0, e - b), text: s.text, bg: s.bg))
            } else if !s.text.isEmpty {
                // A wrapper with no timing of its own: its text belongs to what holds it.
                if spans.isEmpty { loose += s.text } else { spans[spans.count - 1].text += s.text }
            }
        case "p" where inP:
            inP = false
            let main = parts.filter { !$0.bg }
            let text = (main.isEmpty ? loose : main.map(\.text).joined())
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty || !parts.isEmpty else { return }
            lines.append(LyricLine(start: begin, dur: end >= 0 ? end - begin : -1, text: text, parts: parts, agent: agent))
        default: break
        }
    }
}

// MARK: Fetching

/// What every source answered for a song.
struct LyricsSearch {
    /// The best lyrics found, nil when none.
    var best: Lyrics?
    /// A source couldn't be asked (offline, a timeout, a server error, cancelled): "none"
    /// isn't sure, and the song mustn't be remembered as having none.
    var failed: Bool
    /// One per source: what it answered (counts and statuses only), for the playback log.
    var notes: [String]
    /// Seconds the search took.
    var elapsed: Double
}

/// One source's answer.
struct LyricsProviderResult {
    var name: String
    var found: [Lyrics]
    /// It couldn't be asked, or not completely: its "none" isn't sure.
    var failed: Bool
    var note: String
}

private enum LyricsOutcome {
    case provider(LyricsProviderResult)
    case deadline
}

/// A source's HTTP answer that is neither the lyrics nor a clean "not found".
struct LyricsHTTPError: Error {
    var status: Int
}

enum LyricsService {
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        // Fail rather than wait long when offline: the search goes on with the other sources.
        c.timeoutIntervalForRequest = 8
        c.timeoutIntervalForResource = 20
        return URLSession(configuration: c)
    }()

    /// LRCLib asks clients to say who they are.
    private static let userAgent = "Hops-iOS (personal port of ytm-rs; https://github.com/torstfugl/hops)"

    /// How long into a search the slower sources stop being waited for once anything has been
    /// found (while nothing has, each source runs on to its own request timeouts).
    private static let softDeadline: UInt64 = 9_000_000_000

    private static let providerCount = 3

    /// The best lyrics found for a song, nil when no source has any. Throws when none were
    /// found but a source couldn't be asked, so that the song isn't remembered as having none.
    static func fetch(_ track: Track, duration: Double) async throws -> Lyrics? {
        let result = await search(track, durations: [track.duration ?? 0, duration])
        if let best = result.best { return best }
        if result.failed { throw PlaybackError.network("A lyrics source couldn't be reached.") }
        return nil
    }

    /// Asks Unison, LRCLib and YouTube Music together and takes the best answer: word-timed
    /// over line-synced over plain (`Lyrics.rank`). Unison's synced lyrics end the search at
    /// once; otherwise every source is waited for, but no longer than `softDeadline` into the
    /// search once anything has been found.
    /// `durations`: the lengths the song might have, the most trusted first (the list's, the
    /// player's); zeros are left out.
    static func search(_ track: Track, durations: [Double]) async -> LyricsSearch {
        let started = Date()
        let q = LyricsQuery(track, durations: durations)
        let collected: [LyricsProviderResult] = await withTaskGroup(of: LyricsOutcome.self, returning: [LyricsProviderResult].self) { group in
            group.addTask {
                let r = await LyricsService.fetchUnison(q)
                return LyricsOutcome.provider(r)
            }
            group.addTask {
                let r = await LyricsService.fetchLRCLib(q)
                return LyricsOutcome.provider(r)
            }
            group.addTask {
                let r = await LyricsService.fetchYouTube(q)
                return LyricsOutcome.provider(r)
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: LyricsService.softDeadline)
                return LyricsOutcome.deadline
            }
            var results = [LyricsProviderResult]()
            var pastDeadline = false
            while let outcome = await group.next() {
                switch outcome {
                case .deadline:
                    pastDeadline = true
                case .provider(let r):
                    results.append(r)
                }
                if results.count == LyricsService.providerCount { break }
                let best = LyricsService.bestOf(results)
                if let b = best, b.rank <= 1 { break }
                if pastDeadline, best != nil { break }
            }
            // The deadline's sleep and any source still asking stop here.
            group.cancelAll()
            return results
        }
        var notes = collected.map { "\($0.name): \($0.note)" }
        for name in ["Unison", "LRCLib", "YouTube"] where !collected.contains(where: { $0.name == name }) {
            notes.append("\(name): not waited for")
        }
        let best = bestOf(collected)
        let failed = collected.count < providerCount || collected.contains { $0.failed }
        return LyricsSearch(best: best, failed: failed, notes: notes, elapsed: Date().timeIntervalSince(started))
    }

    private static func bestOf(_ results: [LyricsProviderResult]) -> Lyrics? {
        var best: Lyrics?
        for r in results {
            for l in r.found {
                if let b = best {
                    if l.rank < b.rank { best = l }
                } else {
                    best = l
                }
            }
        }
        return best
    }

    /// A GET's status and body; throws only when the request couldn't be made.
    private static func get(_ url: URL) async throws -> (Int, Data) {
        var req = URLRequest(url: url)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await session.data(for: req)
        return ((resp as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    /// URLComponents leaves "+" as it is in query values, which servers read as a space.
    private static func plusEncoded(_ query: String?) -> String? {
        query?.replacingOccurrences(of: "+", with: "%2B")
    }

    /// A short, secret-free description of a failure for the log.
    private static func describe(_ error: Error) -> String {
        if let e = error as? LyricsHTTPError { return "HTTP \(e.status)" }
        if let e = error as? URLError {
            if e.code == .cancelled { return "cancelled" }
            if e.code == .timedOut { return "timed out" }
            return "error \(e.code.rawValue)"
        }
        if error is CancellationError { return "cancelled" }
        return "error"
    }

    // MARK: Unison

    /// Unison, asked as the desktop asks it: the video id and the names as YouTube shows them.
    private static func fetchUnison(_ q: LyricsQuery) async -> LyricsProviderResult {
        let name = "Unison"
        var c = URLComponents(string: "https://unison.betterlyrics.org/lyrics")!
        var items = [
            URLQueryItem(name: "v", value: q.videoId),
            URLQueryItem(name: "song", value: q.title),
            URLQueryItem(name: "artist", value: q.artist),
        ]
        if q.primarySeconds > 0 { items.append(URLQueryItem(name: "duration", value: String(q.primarySeconds))) }
        if let a = q.album { items.append(URLQueryItem(name: "album", value: a)) }
        c.queryItems = items
        c.percentEncodedQuery = plusEncoded(c.percentEncodedQuery)
        guard let url = c.url else {
            return LyricsProviderResult(name: name, found: [], failed: false, note: "no query")
        }
        do {
            let (status, data) = try await get(url)
            if status == 404 {
                return LyricsProviderResult(name: name, found: [], failed: false, note: "404")
            }
            guard status == 200 else {
                return LyricsProviderResult(name: name, found: [], failed: true, note: "HTTP \(status)")
            }
            guard let json = JSON(data: data) else {
                return LyricsProviderResult(name: name, found: [], failed: true, note: "200, unreadable")
            }
            guard let lyrics = unisonLyrics(json["data"], seconds: q.primarySeconds) else {
                return LyricsProviderResult(name: name, found: [], failed: false, note: "200, none usable")
            }
            return LyricsProviderResult(name: name, found: [lyrics], failed: false, note: "\(syncName(lyrics.sync)) \(lyrics.lines.count) lines")
        } catch {
            return LyricsProviderResult(name: name, found: [], failed: true, note: describe(error))
        }
    }

    private static func unisonLyrics(_ d: JSON, seconds: Int) -> Lyrics? {
        guard let format = d["format"].string, let text = d["lyrics"].string else { return nil }
        let songMs = seconds * 1000
        var credit = "Unison"
        if let name = d["submitter"]["displayName"].string, !name.isEmpty { credit += " · \(name)" }
        switch format {
        case "ttml":
            let t = LyricsParse.ttml(text, songMs: songMs)
            guard !t.lines.isEmpty else { return nil }
            return Lyrics(lines: t.lines, sync: t.wordSynced ? .word : .line, source: "Unison", credit: credit, rank: t.wordSynced ? 0 : 1)
        case "lrc":
            let lines = LyricsParse.lrc(text, songMs: songMs)
            guard !lines.isEmpty else { return nil }
            let word = d["syncType"].string == "richsync" || lines.contains { !$0.parts.isEmpty }
            return Lyrics(lines: lines, sync: word ? .word : .line, source: "Unison", credit: credit, rank: word ? 0 : 1)
        case "plain":
            let lines = LyricsParse.plain(text)
            return lines.isEmpty ? nil : Lyrics(lines: lines, sync: .none, source: "Unison", credit: credit, rank: 3)
        default:
            return nil
        }
    }

    private static func syncName(_ s: LyricsSync) -> String {
        switch s {
        case .word: return "word"
        case .line: return "line"
        case .none: return "plain"
        }
    }

    // MARK: LRCLib

    private struct LRCLibAttempt {
        /// For the log: "t+a", "q", "split", "t", "get".
        var label: String
        /// "search" or "get".
        var endpoint: String
        var items: [URLQueryItem]
    }

    /// The asks, broadest last: title and first artist; title and artist as free text; a
    /// channel upload's "Artist - Title" read the other way; the title alone (matched to the
    /// artist here); and LRCLib's exact lookup by length.
    private static func lrclibAttempts(_ q: LyricsQuery) -> [LRCLibAttempt] {
        var out = [LRCLibAttempt]()
        let main = q.mainArtist
        if !main.isEmpty {
            out.append(LRCLibAttempt(label: "t+a", endpoint: "search", items: [
                URLQueryItem(name: "track_name", value: q.core),
                URLQueryItem(name: "artist_name", value: main),
            ]))
        }
        let free = q.fullArtist.isEmpty ? q.core : "\(q.core) \(q.fullArtist)"
        out.append(LRCLibAttempt(label: "q", endpoint: "search", items: [URLQueryItem(name: "q", value: free)]))
        if let s = q.split, let artist = s.artists.first {
            out.append(LRCLibAttempt(label: "split", endpoint: "search", items: [
                URLQueryItem(name: "track_name", value: s.title),
                URLQueryItem(name: "artist_name", value: artist),
            ]))
        }
        out.append(LRCLibAttempt(label: "t", endpoint: "search", items: [URLQueryItem(name: "track_name", value: q.core)]))
        if !main.isEmpty, q.primarySeconds > 0 {
            var items = [
                URLQueryItem(name: "track_name", value: q.core),
                URLQueryItem(name: "artist_name", value: main),
                URLQueryItem(name: "duration", value: String(q.primarySeconds)),
            ]
            if let a = q.album { items.append(URLQueryItem(name: "album_name", value: LyricsNames.core(a))) }
            out.append(LRCLibAttempt(label: "get", endpoint: "get", items: items))
        }
        return out
    }

    /// An attempt's records: none for a clean "not found"; throws when LRCLib couldn't be asked.
    private static func run(_ a: LRCLibAttempt) async throws -> [LRCLibHit] {
        var c = URLComponents(string: "https://lrclib.net/api/\(a.endpoint)")!
        c.queryItems = a.items
        c.percentEncodedQuery = plusEncoded(c.percentEncodedQuery)
        guard let url = c.url else { return [] }
        let (status, data) = try await get(url)
        if a.endpoint == "get" {
            // 404: no such record; 400: LRCLib won't look it up by these (not a failure).
            if status == 404 || status == 400 { return [] }
            guard status == 200 else { throw LyricsHTTPError(status: status) }
            guard let json = JSON(data: data) else { throw LyricsHTTPError(status: status) }
            if let hit = LRCLibHit(json) { return [hit] }
            return []
        }
        guard status == 200 else { throw LyricsHTTPError(status: status) }
        guard let json = JSON(data: data) else { throw LyricsHTTPError(status: status) }
        return json.array.compactMap { LRCLibHit($0) }
    }

    /// LRCLib's best record for the song, asked in up to five ways until one gives synced
    /// lyrics of the song's length. Records are matched by name (title and artist similarity)
    /// and then by length: within 3 s (8 s at most) for synced lyrics, any length for plain.
    private static func fetchLRCLib(_ q: LyricsQuery) async -> LyricsProviderResult {
        let name = "LRCLib"
        guard !q.core.isEmpty else {
            return LyricsProviderResult(name: name, found: [], failed: false, note: "no title")
        }
        var hits = [LRCLibHit]()
        var seen = Set<String>()
        var notes = [String]()
        var failed = false
        var pick: LRCLibPick?
        let started = Date()
        for attempt in lrclibAttempts(q) {
            if Task.isCancelled {
                failed = true
                notes.append("cancelled")
                break
            }
            // A slow LRCLib doesn't keep the lyrics loading for long: what is found so far.
            if Date().timeIntervalSince(started) > 15 {
                failed = true
                notes.append("out of time")
                break
            }
            do {
                let got = try await run(attempt)
                for h in got where !seen.contains(h.key) {
                    seen.insert(h.key)
                    hits.append(h)
                }
                pick = LRCLibPick.choose(hits, for: q)
                notes.append("\(attempt.label) \(got.count)")
                if let p = pick, p.closeness == 0, p.hit.synced != nil { break }
            } catch {
                failed = true
                notes.append("\(attempt.label) \(describe(error))")
            }
        }
        let tried = notes.joined(separator: ", ")
        guard let p = pick else {
            return LyricsProviderResult(name: name, found: [], failed: failed, note: "\(tried) → none of \(hits.count) matched")
        }
        let songMs = Int(((p.hit.duration ?? Double(q.primarySeconds)) * 1000).rounded())
        var out = [Lyrics]()
        if p.usesSynced, let s = p.hit.synced {
            let lines = LyricsParse.lrc(s, songMs: songMs)
            if !lines.isEmpty { out.append(Lyrics(lines: lines, sync: .line, source: "LRCLib", credit: "LRCLib", rank: 2)) }
        }
        if let plain = p.hit.plain {
            let lines = LyricsParse.plain(plain)
            if !lines.isEmpty { out.append(Lyrics(lines: lines, sync: .none, source: "LRCLib", credit: "LRCLib", rank: 4)) }
        } else if let s = p.hit.synced {
            // Only synced lyrics, of another cut of the song: their words, without the times.
            let lines = LyricsParse.lrc(s, songMs: songMs).map { LyricLine(start: 0, dur: 0, text: $0.text) }
            if !lines.isEmpty { out.append(Lyrics(lines: lines, sync: .none, source: "LRCLib", credit: "LRCLib", rank: 4)) }
        }
        let delta = p.offset.map { "Δ\(Int($0.rounded()))s" } ?? "Δ?"
        let kind = p.usesSynced ? "synced" : "plain only"
        return LyricsProviderResult(name: name, found: out, failed: out.isEmpty && failed, note: "\(tried) → \(kind) \(delta)")
    }

    // MARK: YouTube Music

    private static func fetchYouTube(_ q: LyricsQuery) async -> LyricsProviderResult {
        let name = "YouTube"
        do {
            let answer = try await YTMClient.shared.youtubeLyricsAnswer(q.videoId)
            guard let text = answer.text else {
                return LyricsProviderResult(name: name, found: [], failed: false, note: answer.how)
            }
            let lines = LyricsParse.plain(text)
            guard !lines.isEmpty else {
                return LyricsProviderResult(name: name, found: [], failed: false, note: "\(answer.how), empty")
            }
            let lyrics = Lyrics(lines: lines, sync: .none, source: "YouTube Music", credit: nil, rank: 5)
            return LyricsProviderResult(name: name, found: [lyrics], failed: false, note: "\(answer.how) \(lines.count) lines")
        } catch {
            return LyricsProviderResult(name: name, found: [], failed: true, note: describe(error))
        }
    }
}
