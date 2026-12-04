import Foundation

/// A song's names as the lyrics sources are asked for them, and how well a source's answer
/// matches them. YouTube's names carry what LRCLib's don't: "(Official Video)",
/// "(feat. X)", "- 2011 Remaster", "Artist - Title" in a channel's upload, " - Topic" and
/// "VEVO" on the channel, several artists in one string.
struct LyricsQuery {
    /// A title to look up and the artists it goes with.
    struct NamePair {
        var title: String
        var artists: [String]
    }

    let videoId: String
    /// As YouTube Music shows them (what Unison is asked by, as the desktop asks it).
    let title: String
    let artist: String
    /// Nil when what stands there is a count ("1.2B views") or a year rather than an album.
    let album: String?
    /// The title without what marks a version, a video or a guest.
    let core: String
    /// Every credited artist, cleaned, the first first.
    let artists: [String]
    /// The credited artists as one name, cleaned ("Simon & Garfunkel").
    let fullArtist: String
    /// "Left - Right" where the left didn't match the credited artist (a channel's upload of
    /// someone else's song): that reading, asked for only when the others find nothing.
    let split: NamePair?
    /// Lengths (seconds) the song might have, the most trusted first, each once.
    let durations: [Int]
    /// The list's length (trusted, never AVPlayer's doubled figure), when the list shows one.
    let listSeconds: Int?

    var mainArtist: String { artists.first ?? fullArtist }
    var primarySeconds: Int { durations.first ?? 0 }

    init(_ t: Track, durations ds: [Double]) {
        videoId = t.id
        title = t.title
        artist = t.artist
        album = LyricsNames.usableAlbum(t.album)
        var secs = [Int]()
        for d in ds where d.isFinite && d > 0 {
            let s = Int(d.rounded())
            if !secs.contains(s) { secs.append(s) }
        }
        durations = secs
        if let d = t.duration, d.isFinite, d > 0 { listSeconds = Int(d.rounded()) } else { listSeconds = nil }
        let credited = LyricsNames.artists(t.artist)
        artists = credited
        fullArtist = LyricsNames.cleanArtist(t.artist)

        var lookupTitle = t.title
        var alternative: NamePair?
        if let parts = LyricsNames.dashSplit(t.title) {
            let known = LyricsNames.matchList(credited, full: LyricsNames.cleanArtist(t.artist))
            if known.isEmpty || LyricsNames.artistSimilarity(known, parts.left) >= 0.9 {
                // "Artist - Title": the artist's own upload.
                lookupTitle = parts.right
            } else {
                let altArtists = LyricsNames.artists(parts.left)
                let altTitle = LyricsNames.core(parts.right)
                if !altArtists.isEmpty, !altTitle.isEmpty {
                    alternative = NamePair(title: altTitle, artists: altArtists)
                }
            }
        }
        core = LyricsNames.core(lookupTitle)
        split = alternative
    }

    /// The names a hit may match: the song's own, then the "Left - Right" reading.
    var namePairs: [NamePair] {
        var out = [NamePair(title: core, artists: LyricsNames.matchList(artists, full: fullArtist))]
        if let s = split {
            out.append(NamePair(title: s.title, artists: LyricsNames.matchList(s.artists, full: "")))
        }
        return out
    }

    /// How well a hit's names match, nil when they don't: title and artist similarity summed
    /// (each 0...1) over the best of `namePairs`.
    func nameScore(title hitTitle: String, artist hitArtist: String) -> Double? {
        var best: Double?
        for pair in namePairs {
            let t = LyricsNames.titleSimilarity(pair.title, hitTitle)
            if t < 0.75 { continue }
            var a = 0.5
            if !pair.artists.isEmpty {
                a = LyricsNames.artistSimilarity(pair.artists, hitArtist)
                if a < 0.5 { continue }
            }
            let score = t + a
            if best == nil || score > best! { best = score }
        }
        return best
    }

    /// Seconds between a hit's length and the nearest length the song might have; nil when
    /// no length is known. AVPlayer can report twice a song's length for these streams, so a
    /// hit half as long as such a figure counts by its double as well.
    func offset(seconds hit: Double) -> Double? {
        guard !durations.isEmpty else { return nil }
        var best = Double.greatestFiniteMagnitude
        for d in durations {
            let ds = Double(d)
            best = min(best, abs(hit - ds))
            // Only for the player's figure: the list's length is the song's, and a record half
            // as long is another cut (a short edit), not the same one.
            if d != listSeconds, ds > hit * 1.8 { best = min(best, abs(hit * 2 - ds)) }
        }
        return best
    }
}

enum LyricsNames {
    // MARK: Cleaning

    /// "Left - Right" (hyphen, en or em dash with spaces around it), both sides non-empty.
    static func dashSplit(_ title: String) -> (left: String, right: String)? {
        for sep in [" - ", " – ", " — "] {
            if let r = title.range(of: sep) {
                let left = String(title[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
                let right = String(title[r.upperBound...]).trimmingCharacters(in: .whitespaces)
                if !left.isEmpty, !right.isEmpty { return (left, right) }
            }
        }
        return nil
    }

    /// The title without what marks a version, a video or a guest: every bracketed part
    /// ("(feat. X)", "[Official Video]", "(2011 Remaster)", "(Taylor's Version)"), a
    /// "- Remastered 2011" or "- movie ver." ending, a bare "feat. X" ending and a "| …" ending.
    /// Used on both sides of a comparison, so "(I Can't Get No) Satisfaction" still matches.
    static func core(_ title: String) -> String {
        var t = title
        t = t.replacingOccurrences(of: #"\s*[\(\[【（][^\)\]】）]*[\)\]】）]"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(
            of: #"\s+[-–—]\s+.*\b(remaster|remastered|version|ver|edit|mix|remix|live|mono|stereo|single|radio|demo|acoustic|from|official|video|audio|lyric|lyrics|explicit|visualizer|visualiser)\b.*$"#,
            with: "", options: [.regularExpression, .caseInsensitive]
        )
        t = t.replacingOccurrences(of: #"\s+(feat\.?|ft\.|featuring)\s.*$"#, with: "", options: [.regularExpression, .caseInsensitive])
        t = t.replacingOccurrences(of: #"\s*[|｜].*$"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”‘’"))
        if t.isEmpty { return title.trimmingCharacters(in: .whitespaces) }
        return t
    }

    /// The artist without a channel's " - Topic", "VEVO" or " Official" ending.
    static func cleanArtist(_ raw: String) -> String {
        var a = raw.trimmingCharacters(in: .whitespaces)
        a = a.replacingOccurrences(of: #"\s*-\s*Topic$"#, with: "", options: [.regularExpression, .caseInsensitive])
        a = a.replacingOccurrences(of: #"\s*VEVO$"#, with: "", options: [.regularExpression, .caseInsensitive])
        a = a.replacingOccurrences(of: #"\s+Official(\s+(Channel|Music|YouTube Channel))?$"#, with: "", options: [.regularExpression, .caseInsensitive])
        return a.trimmingCharacters(in: .whitespaces)
    }

    /// Each credited artist: "A, B & C", "A x B", "A feat. B" are three or two.
    static func artists(_ raw: String) -> [String] {
        let a = cleanArtist(raw)
        guard !a.isEmpty else { return [] }
        let marked = a.replacingOccurrences(
            of: #"\s*(,|&|\+|\s[x×]\s|\bfeat\.?(?=\s)|\bft\.(?=\s)|\bfeaturing(?=\s)|\bvs\.?(?=\s))\s*"#,
            with: "\u{1F}", options: [.regularExpression, .caseInsensitive]
        )
        var out = [String]()
        for piece in marked.components(separatedBy: "\u{1F}") {
            let p = piece.trimmingCharacters(in: .whitespaces)
            if !p.isEmpty, !out.contains(p) { out.append(p) }
        }
        return out
    }

    /// The artists a hit's artist is compared against: each one, and all of them as one name.
    static func matchList(_ artists: [String], full: String) -> [String] {
        var out = artists
        if !full.isEmpty, !out.contains(full) { out.append(full) }
        return out
    }

    /// Nil for what isn't an album: a count ("1.2B views", "800K plays") or a year.
    static func usableAlbum(_ album: String?) -> String? {
        guard let a = album?.trimmingCharacters(in: .whitespaces), !a.isEmpty else { return nil }
        let lower = a.lowercased()
        for word in [" views", " view", " plays", " play"] where lower.hasSuffix(word) { return nil }
        if a.range(of: #"^\d{4}$"#, options: .regularExpression) != nil { return nil }
        return a
    }

    // MARK: Comparing

    /// Lowercased, accents and widths folded, "&" and "+" read as "and", everything but
    /// letters and digits a single space.
    static func normalize(_ s: String) -> String {
        var folded = s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        folded = folded.replacingOccurrences(of: "&", with: " and ")
        folded = folded.replacingOccurrences(of: "+", with: " and ")
        var out = String.UnicodeScalarView()
        var lastSpace = true
        for ch in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(ch) {
                out.append(ch)
                lastSpace = false
            } else if !lastSpace {
                out.append(" ")
                lastSpace = true
            }
        }
        return String(out).trimmingCharacters(in: .whitespaces)
    }

    static func compact(_ normalized: String) -> String {
        normalized.replacingOccurrences(of: " ", with: "")
    }

    /// Dice coefficient of the two strings' words (both already normalized).
    static func tokenSimilarity(_ a: String, _ b: String) -> Double {
        let ta = Set(a.split(separator: " ").map(String.init))
        let tb = Set(b.split(separator: " ").map(String.init))
        if ta.isEmpty || tb.isEmpty { return 0 }
        return 2.0 * Double(ta.intersection(tb).count) / Double(ta.count + tb.count)
    }

    /// 1 for the same title (once both are cored), less as they differ.
    static func titleSimilarity(_ query: String, _ hit: String) -> Double {
        let a = normalize(core(query))
        let b = normalize(core(hit))
        if a.isEmpty || b.isEmpty { return 0 }
        let ca = compact(a), cb = compact(b)
        if ca == cb { return 1 }
        let shorter = ca.count <= cb.count ? ca : cb
        let longer = ca.count <= cb.count ? cb : ca
        var score = tokenSimilarity(a, b)
        if shorter.count >= 4, longer.contains(shorter) {
            score = max(score, 0.6 + 0.3 * Double(shorter.count) / Double(longer.count))
        }
        return score
    }

    /// 1 when the hit's artist is one of `artists` (or all of them), 0.9 when one holds the
    /// other ("Simon" in "Simon & Garfunkel", "TheWeeknd" for "The Weeknd"), else word overlap.
    static func artistSimilarity(_ artists: [String], _ hit: String) -> Double {
        let h = normalize(hit)
        let ch = compact(h)
        guard !ch.isEmpty else { return 0 }
        var best = 0.0
        for q in artists {
            let nq = normalize(q)
            let cq = compact(nq)
            if cq.isEmpty { continue }
            if cq == ch { return 1 }
            if (cq.count >= 3 && ch.contains(cq)) || (ch.count >= 3 && cq.contains(ch)) {
                best = max(best, 0.9)
            }
            best = max(best, tokenSimilarity(nq, h))
        }
        return best
    }
}

// MARK: LRCLib

/// One of LRCLib's records.
struct LRCLibHit {
    var id: Int
    var title: String
    var artist: String
    var album: String
    var duration: Double?
    var synced: String?
    var plain: String?
    var instrumental: Bool

    init?(_ h: JSON) {
        guard let title = h["trackName"].string else { return nil }
        func text(_ k: String) -> String? {
            guard let s = h[k].string, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return s
        }
        self.id = Int(h["id"].double ?? -1)
        self.title = title
        self.artist = h["artistName"].string ?? ""
        self.album = h["albumName"].string ?? ""
        self.duration = h["duration"].double
        self.synced = text("syncedLyrics")
        self.plain = text("plainLyrics")
        self.instrumental = h["instrumental"].bool ?? false
    }

    /// The same record however it was found.
    var key: String { "\(id)|\(title)|\(artist)|\(Int(duration ?? 0))" }
}

/// The hit chosen for a song, with how near its length is.
struct LRCLibPick {
    var hit: LRCLibHit
    /// 0: within 3 s of the song (or the song's length is unknown): synced lyrics are used.
    /// 1: within 8 s: synced lyrics still used (a little early or late at worst).
    /// 2: further, or the record has no length: another cut of the song, plain lyrics only.
    var closeness: Int
    var offset: Double?
    var score: Double

    var usesSynced: Bool { closeness <= 1 && hit.synced != nil }

    /// Among records whose names match: the nearest in length, synced over plain, the
    /// better names, then the nearest.
    static func choose(_ hits: [LRCLibHit], for q: LyricsQuery) -> LRCLibPick? {
        var best: LRCLibPick?
        for h in hits {
            if h.instrumental { continue }
            if h.synced == nil && h.plain == nil { continue }
            guard let score = q.nameScore(title: h.title, artist: h.artist) else { continue }
            var off: Double?
            let closeness: Int
            if q.durations.isEmpty {
                closeness = 0
            } else if let d = h.duration, let o = q.offset(seconds: d) {
                off = o
                closeness = o <= 3 ? 0 : (o <= 8 ? 1 : 2)
            } else {
                closeness = 2
            }
            let candidate = LRCLibPick(hit: h, closeness: closeness, offset: off, score: score)
            if let b = best {
                if candidate.isBetter(than: b) { best = candidate }
            } else {
                best = candidate
            }
        }
        return best
    }

    func isBetter(than other: LRCLibPick) -> Bool {
        if closeness != other.closeness { return closeness < other.closeness }
        if usesSynced != other.usesSynced { return usesSynced }
        if abs(score - other.score) > 0.2 { return score > other.score }
        let a = offset ?? 0, b = other.offset ?? 0
        if a != b { return a < b }
        return score > other.score
    }
}
