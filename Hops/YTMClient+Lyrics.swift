import Foundation

/// What YouTube Music's own Lyrics tab gave for a song.
struct YouTubeLyricsAnswer {
    /// The lyrics as plain text; nil when the song has none there.
    var text: String?
    /// How they were found, for the playback log: "tab", "counterpart tab", "no tab"…
    var how: String
}

extension YTMClient {
    /// YouTube Music's Lyrics tab, as plain text (as `youtubeLyrics`), and when the song has
    /// no such tab, the tab of its counterpart: a music video's lyrics are often only on its
    /// song (the "Song" side of the Song/Video switch), and the other way round.
    /// Throws when YouTube couldn't be asked, so the song isn't remembered as having none.
    func youtubeLyricsAnswer(_ videoId: String) async throws -> YouTubeLyricsAnswer {
        let watch = try await webCall("next", ["videoId": videoId])
        if let id = Self.lyricsBrowseId(watch) {
            let text = try await lyricsPageText(id)
            return YouTubeLyricsAnswer(text: text, how: text == nil ? "empty tab" : "tab")
        }
        guard let other = Self.counterpartId(watch, besides: videoId) else {
            return YouTubeLyricsAnswer(text: nil, how: "no tab")
        }
        let otherWatch = try await webCall("next", ["videoId": other])
        guard let id = Self.lyricsBrowseId(otherWatch) else {
            return YouTubeLyricsAnswer(text: nil, how: "no tab, counterpart neither")
        }
        let text = try await lyricsPageText(id)
        return YouTubeLyricsAnswer(text: text, how: text == nil ? "counterpart empty tab" : "counterpart tab")
    }

    private func lyricsPageText(_ browseId: String) async throws -> String? {
        let page = try await webCall("browse", ["browseId": browseId])
        let text = page["contents"]["sectionListRenderer"]["contents"].array
            .flatMap { $0["musicDescriptionShelfRenderer"]["description"]["runs"].array }
            .compactMap { $0["text"].string }
            .joined()
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }

    /// The Lyrics tab's page (`MPLY…`), whatever language the tab's title is in; nil when the
    /// tab is missing or greyed out.
    private static func lyricsBrowseId(_ watch: JSON) -> String? {
        let tabs = watch["contents"]["singleColumnMusicWatchNextResultsRenderer"]["tabbedRenderer"]["watchNextTabbedResultsRenderer"]["tabs"].array
        for tab in tabs {
            let r = tab["tabRenderer"]
            if r["unselectable"].bool == true { continue }
            if let id = r["endpoint"]["browseEndpoint"]["browseId"].string, id.hasPrefix("MPLY") { return id }
        }
        return nil
    }

    /// The song/video counterpart of `videoId` in the watch page's queue
    /// (`playlistPanelVideoWrapperRenderer.counterpart[].counterpartRenderer`).
    private static func counterpartId(_ watch: JSON, besides videoId: String) -> String? {
        let tabs = watch["contents"]["singleColumnMusicWatchNextResultsRenderer"]["tabbedRenderer"]["watchNextTabbedResultsRenderer"]["tabs"]
        let items = tabs[0]["tabRenderer"]["content"]["musicQueueRenderer"]["content"]["playlistPanelRenderer"]["contents"].array
        for item in items {
            let wrapper = item["playlistPanelVideoWrapperRenderer"]
            guard wrapper.exists else { continue }
            let primary = wrapper["primaryRenderer"]["playlistPanelVideoRenderer"]["videoId"].string
            for c in wrapper["counterpart"].array {
                guard let other = c["counterpartRenderer"]["playlistPanelVideoRenderer"]["videoId"].string else { continue }
                // The wrapper of the song asked for: its other side.
                if primary == videoId, other != videoId { return other }
                if other == videoId, let p = primary, p != videoId { return p }
            }
        }
        return nil
    }
}
