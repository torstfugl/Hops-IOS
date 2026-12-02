import Foundation

/// Links to share or copy, as the desktop app makes them (src/ui/actions.rs `share_url`):
/// a song `https://music.youtube.com/watch?v=ID`, a playlist `/playlist?list=ID`, an album
/// `/browse/MPRE…`, an artist `/channel/UC…`.
enum MusicLinks {
    private static let base = "https://music.youtube.com"

    /// An uploaded album's or artist's page opens only for the account that uploaded it.
    private static let uploadsPrefix = "FEmusic_library_privately_owned_"

    static func song(_ videoId: String) -> URL? {
        guard !videoId.isEmpty else { return nil }
        var c = URLComponents(string: base + "/watch")
        c?.queryItems = [URLQueryItem(name: "v", value: videoId)]
        return c?.url
    }

    static func song(_ track: Track) -> URL? {
        song(track.id)
    }

    /// A playlist, by its id with or without the "VL" browse prefix; a podcast show
    /// ("MPSP…") is shared as its playlist.
    static func playlist(_ id: String) -> URL? {
        var list = id
        if list.hasPrefix("VL") { list = String(list.dropFirst(2)) }
        if list.hasPrefix("MPSP") { list = String(list.dropFirst(4)) }
        guard !list.isEmpty else { return nil }
        var c = URLComponents(string: base + "/playlist")
        c?.queryItems = [URLQueryItem(name: "list", value: list)]
        return c?.url
    }

    static func album(_ browseId: String) -> URL? {
        guard !browseId.isEmpty, !browseId.hasPrefix(uploadsPrefix) else { return nil }
        return pathURL("/browse/", browseId)
    }

    static func artist(_ channelId: String) -> URL? {
        guard !channelId.isEmpty, !channelId.hasPrefix(uploadsPrefix) else { return nil }
        return pathURL("/channel/", channelId)
    }

    /// The link for a page, nil for Library lists and uploads (no public page).
    static func url(for route: Route) -> URL? {
        switch route {
        case .album(let id): return album(id)
        case .playlist(let id): return playlist(id)
        case .artist(let id): return artist(id)
        case .library, .downloads: return nil
        }
    }

    private static func pathURL(_ prefix: String, _ id: String) -> URL? {
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        guard let escaped = id.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: base + prefix + escaped)
    }
}

extension Track {
    /// The page of the song's (first linked) artist, when the list linked one.
    var artistRoute: Route? {
        guard let id = artistId, !id.isEmpty else { return nil }
        return .artist(id)
    }

    /// The page of the song's album, when the list linked one.
    var albumRoute: Route? {
        guard let id = albumId, !id.isEmpty else { return nil }
        return .album(id)
    }

    /// `https://music.youtube.com/watch?v=ID`.
    var shareURL: URL? { MusicLinks.song(id) }
}
