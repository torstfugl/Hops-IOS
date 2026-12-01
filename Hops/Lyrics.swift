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

    static func plain(_ text: String) -> [LyricLine] {
        text.components(separatedBy: "\n").map { LyricLine(start: 0, dur: 0, text: $0.trimmingCharacters(in: .whitespaces)) }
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

enum LyricsService {
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        // Fail rather than wait when offline: the lyrics view shows none and asks again later.
        c.timeoutIntervalForRequest = 12
        c.timeoutIntervalForResource = 15
        return URLSession(configuration: c)
    }()

    /// The best lyrics found for a song, nil when no source has any. Throws when none were
    /// found but a source couldn't be asked (offline, a timeout, a server error), so that the
    /// song isn't remembered as having none.
    static func fetch(_ track: Track, duration: Double) async throws -> Lyrics? {
        let secs = Int(duration.rounded())
        async let unison = fetchUnison(track, seconds: secs)
        async let lrclib = fetchLRCLib(track, seconds: secs)
        var found = [Lyrics]()
        var failure: Error?
        do { if let u = try await unison { found.append(u) } } catch { failure = error }
        do { if let l = try await lrclib { found.append(contentsOf: l) } } catch { failure = error }
        if found.isEmpty {
            do {
                if let text = try await YTMClient.shared.youtubeLyrics(track.id) {
                    let lines = LyricsParse.plain(text)
                    found.append(Lyrics(lines: lines, sync: .none, source: "YouTube Music", credit: nil, rank: 5))
                }
            } catch {
                failure = error
            }
        }
        if let best = found.min(by: { $0.rank < $1.rank }) { return best }
        if let failure { throw failure }
        return nil
    }

    /// A source's answer: nil for "not found" (404), the body for 200, and an error for
    /// anything else, which is a failure to ask rather than a song without lyrics.
    private static func body(_ req: URLRequest) async throws -> Data? {
        let (data, resp) = try await session.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { return nil }
        guard status == 200 else { throw PlaybackError.network("Lyrics source answered HTTP \(status).") }
        return data
    }

    private static func fetchUnison(_ t: Track, seconds: Int) async throws -> Lyrics? {
        var c = URLComponents(string: "https://unison.betterlyrics.org/lyrics")!
        var items = [
            URLQueryItem(name: "v", value: t.id),
            URLQueryItem(name: "song", value: t.title),
            URLQueryItem(name: "artist", value: t.artist),
            URLQueryItem(name: "duration", value: String(seconds)),
        ]
        if let a = t.album { items.append(URLQueryItem(name: "album", value: a)) }
        c.queryItems = items
        guard let url = c.url, let data = try await body(URLRequest(url: url)),
              let json = JSON(data: data) else { return nil }
        let d = json["data"]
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
            let word = lines.contains { !$0.parts.isEmpty }
            return Lyrics(lines: lines, sync: word ? .word : .line, source: "Unison", credit: credit, rank: word ? 0 : 1)
        case "plain":
            let lines = LyricsParse.plain(text)
            return lines.isEmpty ? nil : Lyrics(lines: lines, sync: .none, source: "Unison", credit: credit, rank: 3)
        default:
            return nil
        }
    }

    private static func fetchLRCLib(_ t: Track, seconds: Int) async throws -> [Lyrics]? {
        let title = bareTitle(t.title, artist: t.artist)
        let artist = mainArtist(t.artist)
        guard !title.isEmpty, !artist.isEmpty, seconds > 0 else { return nil }
        var c = URLComponents(string: "https://lrclib.net/api/search")!
        c.queryItems = [URLQueryItem(name: "track_name", value: title), URLQueryItem(name: "artist_name", value: artist)]
        guard let url = c.url else { return nil }
        var req = URLRequest(url: url)
        req.setValue("Hops-iOS (personal port of ytm-rs)", forHTTPHeaderField: "User-Agent")
        guard let data = try await body(req), let hits = JSON(data: data)?.array else { return nil }
        func off(_ h: JSON) -> Int { Int(abs((h["duration"].double ?? 1e9) - Double(seconds)) * 1000) }
        func text(_ h: JSON, _ k: String) -> String? {
            h[k].string.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        }
        let candidates = hits.filter { $0["instrumental"].bool != true && off($0) <= 3000 }
        guard let best = candidates.min(by: { a, b in
            let ka = (text(a, "syncedLyrics") == nil, off(a)), kb = (text(b, "syncedLyrics") == nil, off(b))
            return ka.0 != kb.0 ? !ka.0 : ka.1 < kb.1
        }) else { return nil }
        var out = [Lyrics]()
        if let s = text(best, "syncedLyrics") {
            let lines = LyricsParse.lrc(s, songMs: seconds * 1000)
            if !lines.isEmpty { out.append(Lyrics(lines: lines, sync: .line, source: "LRCLib", credit: "LRCLib", rank: 2)) }
        }
        if let p = text(best, "plainLyrics") {
            out.append(Lyrics(lines: LyricsParse.plain(p), sync: .none, source: "LRCLib", credit: "LRCLib", rank: 4))
        }
        return out.isEmpty ? nil : out
    }

    /// The title without what marks a version: "(feat. X)", "(Official Video)", "- Remastered".
    static func bareTitle(_ title: String, artist: String) -> String {
        var t = title
        let marks = "feat|ft\\.|official|video|audio|lyric|remaster|version|visuali[sz]er|explicit"
        t = t.replacingOccurrences(of: "\\s*[\\(\\[][^\\)\\]]*(\(marks))[^\\)\\]]*[\\)\\]]", with: "", options: [.regularExpression, .caseInsensitive])
        t = t.replacingOccurrences(of: "\\s+-\\s+.*(remaster|version|edit|mix|live).*$", with: "", options: [.regularExpression, .caseInsensitive])
        let main = mainArtist(artist)
        if !main.isEmpty, t.lowercased().hasPrefix(main.lowercased() + " - ") { t = String(t.dropFirst(main.count + 3)) }
        return t.trimmingCharacters(in: .whitespaces)
    }

    static func mainArtist(_ artist: String) -> String {
        for sep in [", ", " & ", " feat", " x "] {
            if let r = artist.range(of: sep, options: .caseInsensitive) { return String(artist[..<r.lowerBound]) }
        }
        return artist
    }
}
